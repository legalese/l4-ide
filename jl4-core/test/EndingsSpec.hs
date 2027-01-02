{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}

-- | The lines that end a running part of a contract, @UNTIL@ and @EXPIRES@
-- (specs/todo/UNTIL-SPEC.md): what is read and what is refused, that what is read
-- is written back as it was, what the checker says of it, and what becomes of a
-- contract that has one.
module EndingsSpec (spec) where

import Base

import qualified Data.ByteString as BS
import Control.Exception (evaluate)
import Data.Char (isDigit)
import qualified Data.Text as T
import Data.Text.Encoding (decodeUtf8)
import Data.Time (UTCTime (..), fromGregorian)
import L4.API.VirtualFS (checkWithImports, vfsFromList)
import L4.EvaluateLazy (EvalConfig (..), EvalDirectiveResult (..), EvalDirectiveValue (..), ReductionOutcome (..), execEvalModuleWithEnv, prettyEvalDirectiveResult, resolveEvalConfig)
import L4.EvaluateLazy.Machine (emptyEnvironment)
import L4.ExactPrint (exactprint)
import L4.Export.Document (buildDocument, defaultExportConfig)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.Lint.Endings (EndingNotice (..), LestAdvice (..), Mind (..))
import L4.Parser (PError (..), execProgramParser)
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..), SrcSpan (..))
import L4.Print (prettyLayout, prettyNFText)
import qualified L4.StateGraph as SG
import L4.Syntax
import L4.TracePolicy (apiDefaultPolicy)
import L4.TypeCheck (prettyCheckErrorWithContext)
import L4.TypeCheck.Types (CheckError (..), CheckErrorWithContext (..), CheckWarning (..), checkErrorCode, severity, Severity (..))
import qualified Optics
import System.Directory (doesFileExist)
import System.Timeout (timeout)
import Test.Hspec

spec :: Spec
spec = do
  describe "what is read" $ do
    for_ forms \ (what, lines') -> do
      it ("checks: " <> what) $ clean lines'
      it ("is written back as it was: " <> what) $ sameText lines'
      it ("is printed so that it reads back the same: " <> what) $ readsBack lines'

    it "is printed so that it reads back the same: the contracts in golden/endings-cases.l4" $
      readsBackText =<< readCases
    it "keeps each ending line with its own HENCE, in order" $ do
      e <- endedOf several
      case e of
        Ended _ ends _ next -> do
          map (isJust . endingHence) ends `shouldBe` [True, False, True]
          isJust next `shouldBe` False
        _ -> expectationFailure "no ending"
    it "gives a HENCE under the part to the only line" $ do
      e <- endedOf ["UNTIL PARTY Buyer DOES terminate", "  sale", "HENCE deposit"]
      case e of
        Ended _ [line] _ next -> (isJust (endingHence line), isJust next) `shouldBe` (False, True)
        _ -> expectationFailure "not one ending"
    it "ends the part, and not what stands beside the brackets" $ do
      e <- endedOf ["(UNTIL PARTY Buyer DOES terminate", "   sale)", "RAND deposit"]
      case e of
        Ended _ _ part _ -> prettyLayout part `shouldBe` "sale"
        _ -> expectationFailure "no ending"

  describe "names" $ do
    it "has the day that a notice names in the last day, the withdrawal, the condition and what follows" $
      clean
        [ "EXPIRES ON end"
        , "  WHEN PARTY Buyer DOES `give notice` end PROVIDED end AT LEAST (THE TIME OF THE ACTION PLUS 45)"
        , "  UNLESS PARTY Buyer DOES `withdraw` end WITHIN 5"
        , "    sale"
        , "HENCE PARTY Buyer MUST pay WITHIN (end DIVIDED BY 10)" ]
    it "has the time of the notice as THE JOIN in the last day" $
      clean ["EXPIRES ON (THE JOIN PLUS 45)", "  WHEN PARTY Buyer DOES terminate", "    sale"]
    it "has no value for a name bound by one of two acts" $
      errorsOf ["UNTIL PARTY Buyer DOES `give notice` d OR PARTY Seller DOES terminate", "  sale", "HENCE PARTY Buyer MUST pay WITHIN d"]
        `shouldReturn` ["check/unknown-identifier"]
    it "has no such name in the part" $
      errorsOf ["UNTIL PARTY Buyer DOES `give notice` d", "  PARTY Buyer MUST pay WITHIN d"]
        `shouldReturn` ["check/unknown-identifier"]

  describe "what is refused, where, and with which code" $ do
    refuses "UNTIL in a duty" ["PARTY Seller MUST deliver UNTIL PARTY Buyer DOES terminate"] (0, 26) "parse/ending-misplaced" "Only a ban"
    refuses "UNTIL in a permission" ["PARTY Seller MAY deliver UNTIL PARTY Buyer DOES terminate"] (0, 25) "parse/ending-misplaced" "Only a ban"
    refuses "UNTIL after a name" ["sale UNTIL PARTY Buyer DOES terminate"] (0, 5) "parse/ending-misplaced" "stands over what it ends"
    refuses "UNTIL after brackets" ["(sale RAND sale) UNTIL PARTY Buyer DOES terminate"] (0, 17) "parse/ending-misplaced" "stands over what it ends"
    refuses "UNTIL under a list" ["sale", "RAND sale", "UNTIL PARTY Buyer DOES terminate"] (2, 0) "parse/ending-misplaced" "stands over what it ends"
    refuses "EXPIRES after a name" ["sale EXPIRES ON 90"] (0, 5) "parse/ending-misplaced" "stands over what it ends"
    refuses "a time after a ban's UNTIL" ["PARTY Seller SHANT leak UNTIL PARTY Buyer DOES terminate WITHIN 5"] (0, 24) "parse/ending-hence-unclear" "how long the ban lasts"
    refuses "a HENCE after a ban's UNTIL" ["PARTY Seller SHANT leak UNTIL PARTY Buyer DOES terminate HENCE deposit"] (0, 24) "parse/ending-hence-unclear" "when the ban is kept"
    refuses "one HENCE under two endings" ["UNTIL PARTY Buyer DOES terminate", "UNTIL PARTY Seller DOES terminate", "  sale", "HENCE deposit"] (3, 0) "parse/ending-hence-unclear" "which of them"
    refuses "a HENCE between the ending line and the part" ["UNTIL PARTY Buyer DOES terminate", "    sale", "  HENCE deposit"] (2, 2) "parse/ending-hence-unclear" "left of the part"
    refuses "a LEST between the ending line and the part" ["UNTIL PARTY Buyer DOES terminate", "    PARTY Seller MUST pay WITHIN 5", "  LEST deposit"] (2, 2) "parse/ending-hence-unclear" "left of the part"
    refuses "a second HENCE" ["UNTIL PARTY Buyer DOES terminate HENCE deposit", "  sale", "HENCE deposit"] (2, 0) "parse/ending-hence-unclear" "already has a HENCE"
    it "a last day that is no day" $
      errorsOf ["EXPIRES ON \"soon\"", "  sale"] `shouldReturn` ["check/last-day-not-a-day"]
    it "a length that is no length" $
      errorsOf ["EXPIRES AFTER TRUE", "  sale"] `shouldReturn` ["check/last-day-not-a-day"]

  describe "what the checker says" $ do
    it "names the price that is dropped, and shows the clause to write beside the part" $ do
      ns <- noticesOf ["UNTIL PARTY Buyer DOES terminate", "  PARTY Seller MUST deliver WITHIN 10 HENCE PARTY Buyer MUST pay WITHIN 30"]
      [ (n.after, n.duty, n.beside) | n@PerformanceUnpaid {} <- ns ] `shouldBe`
        [("PARTY Seller DOES deliver", "PARTY Buyer MUST pay WITHIN 30", "PARTY Seller MAY deliver WITHIN 10 HENCE (PARTY Buyer MUST pay WITHIN 30)")]
    it "the clause it shows checks, and is not itself warned of" $
      noticesOf
        [ "(UNTIL PARTY Buyer DOES terminate"
        , "   PARTY Seller MUST deliver WITHIN 10)"
        , "RAND PARTY Seller MAY deliver HENCE PARTY Buyer MUST pay WITHIN 30" ] `shouldReturn` []
    it "keeps the condition of the act in that clause, and says what the clause does not do" $ do
      ns <- noticesOf ["UNTIL PARTY Buyer DOES terminate", "  PARTY Seller MUST `give notice` n PROVIDED n AT LEAST 50 HENCE PARTY Buyer MUST pay WITHIN 30"]
      [ (n.beside, n.mind) | n@PerformanceUnpaid {} <- ns ] `shouldBe`
        [("PARTY Seller MAY `give notice` n PROVIDED (n AT LEAST 50) HENCE (PARTY Buyer MUST pay WITHIN 30)", [NoTimeLimit])]
    it "says that a clause for a round of work is for one round" $ do
      ns <- noticesOf ["UNTIL PARTY Buyer DOES terminate", "  rounds", "", "#GIVETH A DEONTIC Party Act", "#rounds MEANS", "PARTY Seller MUST deliver WITHIN 30 HENCE (PARTY Buyer MUST pay WITHIN 30) RAND rounds"]
      [ n.mind | n@PerformanceUnpaid {} <- ns ] `shouldBe` [[OnlyOnce]]
    it "names an input that the clause would lose" $ do
      ns <- noticesOf ["UNTIL PARTY Buyer DOES terminate", "  owing 5", "", "#GIVEN price IS A NUMBER", "#GIVETH A DEONTIC Party Act", "#owing price MEANS", "PARTY Seller MUST deliver WITHIN 10 HENCE PARTY Buyer MUST `give notice` price WITHIN 30"]
      [ n.mind | n@PerformanceUnpaid {} <- ns ] `shouldBe` [[InputsOutside ["price"]]]
    it "leaves the time out of the clause where it would count from another day" $ do
      ns <- noticesOf ["UNTIL PARTY Buyer DOES terminate", "  PARTY Seller MUST pay WITHIN 5 HENCE PARTY Seller MUST deliver WITHIN 10 HENCE PARTY Buyer MUST pay WITHIN 30"]
      [ (n.beside, n.mind) | n@PerformanceUnpaid {} <- ns ] `shouldBe` [("PARTY Seller MAY deliver HENCE (PARTY Buyer MUST pay WITHIN 30)", [NoTimeLimit])]
    it "finds the price through the name of the part" $
      kinds ["UNTIL PARTY Buyer DOES terminate", "  sale"] `shouldReturn` ["lint/ending-drops-a-duty"]
    it "says nothing of the same party's next duty" $
      kinds ["UNTIL PARTY Buyer DOES terminate", "  PARTY Seller MUST deliver WITHIN 10 HENCE PARTY Seller MUST deliver WITHIN 20"] `shouldReturn` []
    it "says nothing of a duty after a failure, which is kept" $
      kinds ["UNTIL PARTY Buyer DOES terminate", "  PARTY Seller MUST deliver WITHIN 10 LEST PARTY Seller MUST pay WITHIN 30"] `shouldReturn` []
    it "says that a second instalment of damages is dropped, and shows the two side by side" $ do
      ns <- noticesOf ["UNTIL PARTY Buyer DOES terminate", "  PARTY Seller MUST deliver WITHIN 10 LEST PARTY Seller MUST pay WITHIN 30 HENCE PARTY Seller MUST pay WITHIN 60"]
      [ (n.after, n.duty, n.beside) | n@InstalmentDropped {} <- ns ] `shouldBe`
        [("PARTY Seller DOES pay", "PARTY Seller MUST pay WITHIN 60", "((PARTY Seller MUST pay WITHIN 30) RAND (PARTY Seller MUST pay WITHIN 60))")]
      kinds ["UNTIL PARTY Buyer DOES terminate", "  PARTY Seller MUST deliver WITHIN 10 LEST ((PARTY Seller MUST pay WITHIN 30) RAND (PARTY Seller MUST pay WITHIN 60))"] `shouldReturn` []
    it "says nothing of a cure that leads back into the contract" $
      kinds ["UNTIL PARTY Buyer DOES terminate", "  monthly"] `shouldReturn` []
    it "says that what follows an inner ending is dropped, and shows a clause for it" $ do
      ns <- noticesOf ["UNTIL PARTY Seller DOES terminate", "  UNTIL PARTY Buyer DOES terminate", "    PARTY Seller MUST deliver WITHIN 10", "  HENCE deposit"]
      [ (n.follows, n.again, n.mind) | n@FollowsDropped {} <- ns ] `shouldBe` [("deposit", Just "PARTY Buyer MAY terminate HENCE deposit", [NoTimeLimit])]
    it "shows a clause that runs for an inner last day, and none where one clause cannot do the same" $ do
      let outer inner = ["UNTIL PARTY Seller DOES terminate"] <> map ("  " <>) inner <> ["    PARTY Seller MUST deliver WITHIN 10", "  HENCE deposit"]
          shown inner = (\ ns -> [ n.again | n@FollowsDropped {} <- ns ]) <$> noticesOf (outer inner)
      shown ["EXPIRES ON 90"] `shouldReturn` [Just "(EXPIRES ON 90\n   FULFILLED\n HENCE deposit)"]
      fst <$> answers ["(UNTIL PARTY Seller DOES terminate", "   sale)", "RAND (EXPIRES ON 90", "        FULFILLED", "      HENCE deposit)"] ["PARTY Seller DOES terminate AT 5", "(WAITUNTIL 91)"]
        `shouldReturn` "FULFILLED RAND PARTY Seller MUST pay WITHIN 29 HENCE FULFILLED"
      shown ["UNTIL PARTY Buyer DOES terminate OR PARTY Buyer DOES leak"] `shouldReturn` [Nothing]
      shown ["UNTIL ANY PARTY DOES leak"] `shouldReturn` [Nothing]
      shown ["EXPIRES ON end", "  WHEN PARTY Buyer DOES `give notice` end"] `shouldReturn` [Nothing]
    it "warns of a LEST that starts its own round again, which the ending will keep" do
      let warned = ["lint/ending-keeps-the-next-round"]
          rounds remedy = ["UNTIL PARTY Buyer DOES terminate", "  round", "", "#GIVETH A DEONTIC Party Act", "#round MEANS", "PARTY Seller MUST deliver WITHIN 30 HENCE round LEST " <> remedy]
      kinds (rounds "round") `shouldReturn` warned
      kinds (rounds "((PARTY Seller MUST pay WITHIN 10) RAND round)") `shouldReturn` warned
      kinds (rounds "helper" <> ["", "#GIVETH A DEONTIC Party Act", "#helper MEANS (PARTY Seller MUST pay WITHIN 10) RAND round"]) `shouldReturn` warned
      kinds (rounds "other" <> ["", "#GIVETH A DEONTIC Party Act", "#other MEANS PARTY Buyer MUST pay WITHIN 10 HENCE round"]) `shouldReturn` warned
      -- the Seller is still the one in breach, so the Buyer's act does not cure it
      kinds (rounds "PARTY Buyer MUST pay WITHIN 5 HENCE round") `shouldReturn` warned
      kinds (rounds "PARTY Seller MUST pay WITHIN 5 LEST (PARTY Buyer MUST pay WITHIN 5 HENCE round)") `shouldReturn` warned
      -- after the Buyer's own failure, theirs is the act that cures
      kinds (rounds "(PARTY Buyer MUST pay WITHIN 5 LEST (PARTY Buyer MUST pay WITHIN 5 HENCE round))") `shouldReturn` []
      kinds (rounds "PARTY Seller MUST pay WITHIN 5 HENCE deposit LEST round") `shouldReturn` ("lint/ending-drops-an-instalment" : warned)
      kinds ["EXPIRES ON 90", "  round", "", "#GIVETH A DEONTIC Party Act", "#round MEANS", "PARTY Seller MUST deliver WITHIN 30 HENCE round LEST round"] `shouldReturn` warned
    it "names the rule and the line of the LEST" $ do
      ns <- noticesOf ["UNTIL PARTY Buyer DOES terminate", "  round", "", "#GIVETH A DEONTIC Party Act", "#round MEANS", "PARTY Seller MUST deliver WITHIN 30 LEST round"]
      [ (n.rule, fmap (\ r -> r.start.line) n.site) | n@RoundKeptByLest {} <- ns ] `shouldBe` [("round", Just (bodyLine + 5))]
    it "says nothing where the next round follows the late payment, or there is none" do
      let rounds remedy = ["UNTIL PARTY Buyer DOES terminate", "  round", "", "#GIVETH A DEONTIC Party Act", "#round MEANS", "PARTY Seller MUST deliver WITHIN 30 HENCE round LEST " <> remedy]
      kinds (rounds "PARTY Seller MUST pay WITHIN 10 HENCE round LEST BREACH BY Seller") `shouldReturn` []
      kinds (rounds "PARTY Seller MUST pay WITHIN 10") `shouldReturn` []
    it "takes a party given as an input to be the one in breach" $
      kinds
        [ "UNTIL PARTY Buyer DOES terminate", "  round Seller", ""
        , "#GIVEN t IS A Party", "#GIVETH A DEONTIC Party Act"
        , "#round t MEANS PARTY t MUST deliver WITHIN 30 HENCE round t LEST late t", ""
        , "#GIVEN who IS A Party", "#GIVETH A DEONTIC Party Act"
        , "#late who MEANS PARTY who MUST pay WITHIN 10 HENCE round who" ] `shouldReturn` []
    it "knows the members of an EVERY by their variable" $ do
      let rounds remedy =
            [ "UNTIL PARTY Buyer DOES terminate", "  round", "", "#GIVETH A DEONTIC Party Act", "#round MEANS"
            , "EVERY t IN (LIST Seller) MUST deliver WITHIN 30", "  ONCE ALL HAVE", "  HENCE round", "  LEST " <> remedy ]
      kinds (rounds "(PARTY t MUST pay WITHIN 10 HENCE round)") `shouldReturn` []
      kinds (rounds "(EVERY l IN (LIST Buyer) MUST pay WITHIN 10 ONCE ALL HAVE HENCE round)") `shouldReturn` ["lint/ending-keeps-the-next-round"]
    it "stops at a rule it has been through, in a cycle that does not come back" do
      let next k = T.pack (show (if k >= 16 then k - 14 else k + 1))
          rule n hence lest = ["#GIVETH A DEONTIC Party Act", "#r" <> T.pack (show n) <> " MEANS", "PARTY Seller MUST deliver WITHIN 5 HENCE r" <> hence <> " LEST r" <> lest]
      -- r1 leads into r2 to r16, which lead to each other and never back to it
      ns <- noticesOf (["UNTIL PARTY Buyer DOES terminate", "  r1", ""] <> rule (1 :: Int) "2" "2" <> concat
        [ rule n (next n) (next (if n >= 16 then 2 else n + 1)) | n <- [2 .. 16 :: Int] ])
      sort [ n.rule | n@RoundKeptByLest {} <- ns ] `shouldBe` sort [ "r" <> T.pack (show n) | n <- [2 .. 16 :: Int] ]
    it "says nothing of such a LEST where no ending would keep it, or the ending is in the round" do
      kinds ["round", "", "#GIVETH A DEONTIC Party Act", "#round MEANS", "PARTY Seller MUST deliver WITHIN 30 LEST round"] `shouldReturn` []
      kinds ["round", "", "#GIVETH A DEONTIC Party Act", "#round MEANS", "UNTIL PARTY Buyer DOES terminate", "  PARTY Seller MUST deliver WITHIN 30 LEST round"] `shouldReturn` []
      kinds ["UNTIL PARTY Buyer DOES terminate", "  PARTY Seller MAY deliver WITHIN 30 HENCE deposit LEST c"] `shouldReturn` []
    it "does not take a time without end over a contract whose rules lead to each other" $
      -- each LEST is read once: this took a time exponential in the number of rules
      kinds (["UNTIL PARTY Buyer DOES terminate", "  r1", ""] <> concat
        [ ["#GIVETH A DEONTIC Party Act", "#r" <> T.pack (show n) <> " MEANS", "PARTY Seller MUST deliver WITHIN 5 HENCE r" <> next n <> " LEST r" <> next (n + 1)]
        | n <- [1 .. 16 :: Int], let next k = T.pack (show (k `mod` 16 + 1)) ])
        -- after eight failures each rule is back to itself
        `shouldReturn` replicate 16 "lint/ending-keeps-the-next-round"
    it "says that a time on an ending line does not end the part" $
      kinds ["UNTIL PARTY Buyer DOES terminate WITHIN 10", "  PARTY Seller MUST deliver WITHIN 60"] `shouldReturn` ["lint/time-on-an-ending-line"]
    it "says nothing of the time to withdraw a notice in" $
      kinds ["EXPIRES ON end", "  WHEN PARTY Buyer DOES `give notice` end", "  UNLESS PARTY Buyer DOES `withdraw` end WITHIN 5", "    PARTY Seller MUST deliver WITHIN 60"] `shouldReturn` []
    it "warns of a ban on the act that ends the part it is in" $
      kinds ["UNTIL PARTY Seller DOES leak", "  PARTY Seller SHANT leak"] `shouldReturn` ["lint/ending-act-is-forbidden", "lint/ban-ends-with-the-term"]
    it "says nothing of a ban on another act of the same name" $
      kinds ["UNTIL PARTY Seller DOES `give notice` 6", "  PARTY Seller SHANT `give notice` 5"] `shouldReturn` ["lint/ban-ends-with-the-term"]
    it "says nothing of the recipe that keeps the ban" $
      kinds ["PARTY Seller SHANT act PROVIDED `is a leak` act", "  UNTIL PARTY Seller DOES act PROVIDED NOT `is a leak` act"] `shouldReturn` []
    it "warns of a misspelt act, which any act would match" $
      kinds ["UNTIL PARTY Buyer DOES termnate", "  PARTY Seller MUST deliver WITHIN 60"] `shouldReturn` ["lint/ending-names-no-act"]
    it "says nothing where the name is asked about" $
      kinds ["UNTIL PARTY Buyer DOES act PROVIDED `is a leak` act", "  PARTY Seller MUST deliver WITHIN 60"] `shouldReturn` []
    it "names UNTIL where a contract is left by an ROR" $ do
      ns <- noticesOf ["(PARTY Seller MUST deliver WITHIN 10) ROR PARTY Buyer MAY terminate"]
      [ n.heading | n@ExitByRor {} <- ns ] `shouldBe` [Just "UNTIL PARTY Buyer DOES terminate"]
      guarded <- noticesOf ["(PARTY Seller MUST deliver WITHIN 10) ROR PARTY Buyer MAY `give notice` n PROVIDED n AT LEAST 30 AFTER 3"]
      [ n.heading | n@ExitByRor {} <- guarded ] `shouldBe` [Just "UNTIL PARTY Buyer DOES `give notice` n PROVIDED (n AT LEAST 30) AFTER 3"]
    it "says nothing of an ROR of two duties" $
      kinds ["(PARTY Seller MUST deliver WITHIN 10) ROR PARTY Seller MUST pay WITHIN 10"] `shouldReturn` []

  describe "an ROR with a permission that leads on to something (legalese/l4-ide#1673)" $ do
    let thenPay = " HENCE PARTY Seller MUST pay WITHIN 30"
        ror c = ["(PARTY Seller MUST deliver WITHIN 60)", "  ROR (PARTY Buyer MAY terminate" <> c <> thenPay <> ")"]
        nobody = ["(WAITUNTIL 100)"]
        used = ["PARTY Buyer DOES terminate AT 10"]
        kindOf t | "DEONTIC BREACHED" `T.isPrefixOf` t = "BREACH"
                 | "FULFILLED" `T.isPrefixOf` t = "FULFILLED"
                 | otherwise = "open" :: Text
        verdicts body eventss = for eventss \ events -> kindOf . fst <$> answers body (events <> nobody)
        said body = messagesOf "lint/exit-by-ror" body
        -- with a rule of its own for the duty
        named body = body <> ["", "#GIVETH A DEONTIC Party Act", "#slow MEANS PARTY Seller MUST deliver WITHIN 60"]
        one body = said body >>= \ case
          [m] -> pure m
          ms  -> fail ("expected one notice, got " <> show ms)
    it "says that the lapse fulfils the ROR and the duty falls away, as the run does when nobody acts" $ do
      verdicts (ror " WITHIN 20") [[]] `shouldReturn` ["FULFILLED"]
      -- and a duty that was missed before the lapse goes with it
      verdicts ["(PARTY Seller MUST deliver WITHIN 10)", "  ROR (PARTY Buyer MAY terminate WITHIN 20" <> thenPay <> ")"] [[]] `shouldReturn` ["FULFILLED"]
      m <- one (ror " WITHIN 20")
      for_ [ "If nobody does anything, and nothing ends this part of the contract first, the ROR is fulfilled by the end of the permission's time, and the duty on the other side (line ", "falls away, even if it was missed by then"
           , "  PARTY Buyer MAY terminate WITHIN 20\n", "leave it as it is" ] \ t -> m `shouldSatisfy` T.isInfixOf t
      -- and so does the older notice, of a permission with a time and nothing after it
      plain <- one ["(PARTY Seller MUST deliver WITHIN 60)", "  ROR (PARTY Buyer MAY terminate WITHIN 20)"]
      plain `shouldSatisfy` T.isInfixOf "leave it as it is"
    it "says that the ROR is never broken where the permission has no time, as the run does when nobody acts" $ do
      verdicts (ror "") [[]] `shouldReturn` ["open"]
      m <- one (ror "")
      m `shouldSatisfy` T.isInfixOf "the ROR is never broken, even when the duty on the other side (line "
      m `shouldNotSatisfy` T.isInfixOf "is fulfilled by the end"
    it "prints what to write instead, which breaches when nobody acts and keeps what follows the act" $
      for_ ["", " WITHIN 20"] \ t -> for_ [(thenPay, "PARTY Seller MUST deliver WITHIN 60"), (" HENCE deposit", "PARTY Seller MUST deliver WITHIN 60"), (thenPay, "slow"), (" HENCE deposit", "slow")] \ (then_, duty) -> do
        m <- one (named ["(" <> duty <> ")", "  ROR (PARTY Buyer MAY terminate" <> t <> then_ <> ")"])
        -- the three lines as they are printed, moved to the left together and otherwise without a change
        let found = take 3 (dropWhile (not . ("UNTIL" `T.isPrefixOf`) . T.stripStart) (T.lines m))
            printed = [ T.drop (minimum [ T.length x - T.length (T.stripStart x) | x <- found ]) l | l <- found ]
        printed `shouldBe` ["UNTIL PARTY Buyer DOES terminate" <> t, " " <> then_, "  " <> duty]
        -- nobody acts; the duty done early; the permission used and what follows missed; used and what follows done
        verdicts (named printed) [[], ["PARTY Seller DOES deliver AT 5"], used, used <> ["PARTY Seller DOES pay AT 20"]]
          `shouldReturn` ["BREACH", "FULFILLED", "BREACH", "FULFILLED"]
    it "says in words, and not on one line, what has a HENCE or a LEST of its own, or is more than one side" $ do
      m <- one ["(PARTY Seller MUST deliver WITHIN 60 LEST BREACH BY Seller)", "  ROR (PARTY Buyer MAY terminate WITHIN 20 HENCE (PARTY Seller MUST pay WITHIN 30 HENCE deposit))"]
      for_ ["    HENCE ... (what follows the permission now)", "    ... (the other side (line "] \ t -> m `shouldSatisfy` T.isInfixOf t
      three <- one ["(PARTY Seller MUST deliver WITHIN 60)", "  ROR (PARTY Seller MUST pay WITHIN 60)", "  ROR (PARTY Buyer MAY terminate WITHIN 20" <> thenPay <> ")"]
      for_ ["    ... (all the other sides, with ROR between them)", "so that this permission takes nothing away until it is used:"] \ t -> three `shouldSatisfy` T.isInfixOf t
      verdicts ["UNTIL PARTY Buyer DOES terminate WITHIN 20", " " <> thenPay, "  (PARTY Seller MUST deliver WITHIN 60) ROR (PARTY Seller MUST pay WITHIN 60)"] [[], ["PARTY Seller DOES pay AT 50"]]
        `shouldReturn` ["BREACH", "FULFILLED"]
    it "says nothing under an EXPIRES, where the last day can come first and leave a breach" $ do
      let body = ["((PARTY Seller MUST deliver WITHIN 10 LEST PARTY Seller MUST pay WITHIN 50)", "  ROR (PARTY Buyer MAY terminate WITHIN 20" <> thenPay <> "))"]
          ended = "EXPIRES ON 15" : map ("  " <>) body
      kinds body `shouldReturn` ["lint/exit-by-ror"]
      verdicts body [[]] `shouldReturn` ["FULFILLED"]
      said ended `shouldReturn` []
      verdicts ended [[]] `shouldReturn` ["BREACH"]
      -- and where the last day is over a rule that holds the ROR
      said (["EXPIRES ON 15", "  choice", "", "#GIVETH A DEONTIC Party Act", "#choice MEANS"] <> body) `shouldReturn` []
    it "is right that a LEST on the duty does not help: nobody acts, and the ROR is fulfilled" $
      verdicts ["(PARTY Seller MUST deliver WITHIN 60 LEST BREACH BY Seller)", "  ROR (PARTY Buyer MAY terminate WITHIN 20" <> thenPay <> ")"] [[]] `shouldReturn` ["FULFILLED"]
    it "says it whatever the permission leads to, and of a duty under a name" $ do
      for_ ["PARTY Buyer MAY pay WITHIN 5", "PARTY Buyer SHANT pay", "deposit"] \ h ->
        kinds ["(PARTY Seller MUST deliver WITHIN 60)", "  ROR (PARTY Buyer MAY terminate WITHIN 20 HENCE " <> h <> ")"] `shouldReturn` ["lint/exit-by-ror"]
      kinds ["deposit", "  ROR (PARTY Buyer MAY terminate WITHIN 20" <> thenPay <> ")"] `shouldReturn` ["lint/exit-by-ror"]
    it "says nothing of a choice of permissions that each lead on, in which nothing is owed when nobody acts" $ do
      let choice = ["(PARTY Buyer MAY terminate WITHIN 20" <> thenPay <> ")", "  ROR (PARTY Seller MAY deliver WITHIN 9 HENCE PARTY Buyer MUST pay WITHIN 5)"]
      kinds choice `shouldReturn` []
      verdicts choice [[]] `shouldReturn` ["FULFILLED"]
    it "says nothing where the permission has a LEST of its own, or beside a RAND" $ do
      kinds ["(PARTY Seller MUST deliver WITHIN 60)", "  ROR (PARTY Buyer MAY terminate WITHIN 20 HENCE FULFILLED LEST PARTY Seller MUST pay WITHIN 5)"] `shouldReturn` []
      kinds ["(PARTY Seller MUST deliver WITHIN 60)", "  RAND (PARTY Buyer MAY terminate WITHIN 20" <> thenPay <> ")"] `shouldReturn` []

  describe "an ROR with a permission that has a date" $ do
    let ror c = ["(PARTY Buyer MAY terminate " <> c <> ") ROR (PARTY Seller MUST deliver WITHIN 60)"]
        nobody = ["(WAITUNTIL 100)"]
        answerOf body events = fst <$> answers body events
        isBreach = ("DEONTIC BREACHED" `T.isPrefixOf`)
        -- the LEST form and the heading that the one notice of this ROR prints
        formsOf body = do
          ns <- noticesOf body
          case [ (n.lestAdvice, n.heading) | n@ExitByRor {} <- ns ] of
            [(advice, Just heading)] -> pure (case advice of { LestPrinted ls -> Just ls; _ -> Nothing }, heading)
            other -> fail ("expected one notice, got " <> show other)
        -- whether each of these runs ends in a breach, to day 100
        verdicts body eventss = for eventss \ events -> isBreach <$> answerOf body (events <> nobody)
    it "is told of, with the time on the heading to write in its place" $ do
      ns <- noticesOf (ror "WITHIN 20")
      [ (n.dated, n.exit, n.heading) | n@ExitByRor {} <- ns ] `shouldBe`
        [(True, "PARTY Buyer MAY terminate WITHIN 20", Just "UNTIL PARTY Buyer DOES terminate WITHIN 20")]
      opened <- noticesOf (ror "AFTER 5 WITHIN 20")
      [ (n.dated, n.heading) | n@ExitByRor {} <- opened ] `shouldBe` [(True, Just "UNTIL PARTY Buyer DOES terminate AFTER 5 WITHIN 20")]
    it "is not said of a permission with no date as dated" $ do
      ns <- noticesOf ["(PARTY Seller MUST deliver WITHIN 10) ROR PARTY Buyer MAY terminate"]
      [ n.dated | n@ExitByRor {} <- ns ] `shouldBe` [False]
    it "says that the lapse of the permission fulfils the ROR, as the run does when nobody acts" $ do
      -- the sentence is of this run: the permission lapses on day 20, and the duty due on day 60 is never breached
      answerOf (ror "WITHIN 20") nobody `shouldReturn` "FULFILLED"
      -- and a duty that fell due first goes with it
      answerOf ["(PARTY Buyer MAY terminate WITHIN 20) ROR (PARTY Seller MUST deliver WITHIN 10)"] nobody `shouldReturn` "FULFILLED"
      ms <- messagesOf "lint/exit-by-ror" (ror "WITHIN 20")
      [ ("a permission that lapses is fulfilled" `T.isInfixOf` m, "the duty on the other side goes with it" `T.isInfixOf` m, "UNTIL PARTY Buyer DOES terminate WITHIN 20" `T.isInfixOf` m) | m <- ms ]
        `shouldBe` [(True, True, True)]
    it "says that the lapse has to come before any ending, wherever that ending stands" $ do
      let owing = ["((PARTY Seller MUST deliver WITHIN 10 LEST PARTY Seller MUST pay WITHIN 50)", "  ROR (PARTY Buyer MAY terminate WITHIN 20))"]
          under ls = ls <> map ("      " <>) owing
          ends = ["PARTY Seller DOES `give notice` 1 AT 15"]
          condition = "If nobody uses it by then, and nothing ends this part of the contract first, it lapses,"
          said body = messagesOf "lint/exit-by-ror" body >>= \ case
            [m] -> m `shouldSatisfy` T.isInfixOf condition
            ms  -> fail ("expected one notice, got " <> show ms)
      -- no ending: the ROR is fulfilled at the lapse, whatever is done by others
      verdicts owing [[], ends] `shouldReturn` [False, False]
      said owing
      -- a last day before the lapse, on the day of it, and after it
      for_ [(15 :: Int, True), (20, False), (30, False)] \ (day, breach) -> do
        let body = under ["EXPIRES ON " <> T.pack (show day)]
        verdicts body [[]] `shouldReturn` [breach]
        said body
      -- an act that ends the part before the lapse, and nobody doing that act
      let acted = under ["UNTIL PARTY Seller DOES `give notice` 1"]
      verdicts acted [ends, []] `shouldReturn` [True, False]
      said acted
      -- an ROR in the LEST of a permission, and one that is handed to a rule as an input
      let inALest = under ["EXPIRES ON 18", "  PARTY Buyer MAY pay WITHIN 2", "    LEST"]
          asAnInput = under ["term OF"] <> ["", "#GIVEN k IS A DEONTIC Party Act", "#GIVETH A DEONTIC Party Act", "#term MEANS", "  EXPIRES ON 15", "    k"]
      for_ [inALest, asAnInput] \ body -> do
        verdicts body [[]] `shouldReturn` [True]
        said body
    it "says that using it counts as performing unless the same act also ends the part" $ do
      let used = ["PARTY Buyer DOES terminate AT 11"]
      for_ ["", " WITHIN 20"] \ time -> do
        let owing = ["((PARTY Seller MUST deliver WITHIN 10 LEST PARTY Seller MUST pay WITHIN 50)", "  ROR (PARTY Buyer MAY terminate" <> time <> "))"]
            ended = "UNTIL PARTY Buyer DOES terminate" : map ("  " <>) owing
        verdicts owing [used] `shouldReturn` [False]
        verdicts ended [used] `shouldReturn` [True]
        for_ [owing, ended] \ body -> messagesOf "lint/exit-by-ror" body >>= \ case
          [m] -> m `shouldSatisfy` T.isInfixOf "counts as performing the contract, and a breach before it is forgotten, unless the same act also ends this part of the contract"
          ms  -> fail ("expected one notice, got " <> show ms)
    it "says nothing more of a permission with no date than it did" $ do
      ms <- messagesOf "lint/exit-by-ror" ["(PARTY Seller MUST deliver WITHIN 10) ROR PARTY Buyer MAY terminate"]
      [ ("using it counts as performing" `T.isInfixOf` m, "lapses" `T.isInfixOf` m) | m <- ms ] `shouldBe` [(True, False)]
    it "gives a heading that breaches when nobody acts, and that the act ends in time and not after it" $ do
      (_, heading) <- formsOf (ror "WITHIN 20")
      let body = [heading, "  PARTY Seller MUST deliver WITHIN 60"]
      -- nobody acts; used in time; the duty done late, after the lapse; the duty done early, before it
      verdicts body [[], ["PARTY Buyer DOES terminate AT 10"], ["PARTY Seller DOES deliver AT 30"], ["PARTY Seller DOES deliver AT 10"]]
        `shouldReturn` [True, False, False, False]
      -- the act after the time ends nothing
      verdicts body [["PARTY Buyer DOES terminate AT 30"]] `shouldReturn` [True]
    it "gives a heading, with its opening, that breaches when nobody acts" $ do
      (_, heading) <- formsOf (ror "AFTER 5 WITHIN 20")
      let body = [heading, "  PARTY Seller MUST deliver WITHIN 60"]
      answerOf (ror "AFTER 5 WITHIN 20") nobody `shouldReturn` "FULFILLED"
      verdicts body [[], ["PARTY Buyer DOES terminate AT 10"]] `shouldReturn` [True, False]
    it "gives the duty as the LEST of the permission, which begins only when the permission has lapsed" $ do
      (Just lestLines, _) <- formsOf (ror "WITHIN 20")
      lestLines `shouldBe` ["PARTY Buyer MAY terminate WITHIN 20 HENCE FULFILLED", "  LEST PARTY Seller MUST deliver WITHIN 60 OF THE ARMING"]
      -- nobody acts; used in time; the duty done late; the duty done early, which is not taken
      verdicts lestLines [[], ["PARTY Buyer DOES terminate AT 10"], ["PARTY Seller DOES deliver AT 30"], ["PARTY Seller DOES deliver AT 10"]]
        `shouldReturn` [True, False, False, True]
      (Just opened, _) <- formsOf (ror "AFTER 5 WITHIN 20")
      verdicts opened [[], ["PARTY Buyer DOES terminate AT 10"]] `shouldReturn` [True, False]
    it "offers the LEST only where the permission lapses before the duty's last day" $ do
      let noticeOf t = do
            ns <- noticesOf (ror t)
            ms <- messagesOf "lint/exit-by-ror" (ror t)
            case ([ (n.lestAdvice, n.heading) | n@ExitByRor {} <- ns ], ms) of
              ([(advice, Just heading)], [m]) -> pure (advice, heading, "so the duty would begin after its own last day" `T.isInfixOf` m)
              other -> fail ("expected one notice, got " <> show other)
          byHand t = ["PARTY Buyer MAY terminate WITHIN " <> t <> " HENCE FULFILLED", "  LEST PARTY Seller MUST deliver WITHIN 60 OF THE ARMING"]
          repairs = [[], ["PARTY Seller DOES deliver AT 50"], ["PARTY Seller DOES deliver AT 59"], ["PARTY Seller DOES deliver AT 60"], ["PARTY Seller DOES deliver AT 61"], ["PARTY Seller DOES deliver AT 80"], ["PARTY Seller DOES deliver AT 85"]]
      -- 59: both forms, and the repair on day 60, the duty's last day, is the one that is in time
      (advice59, _, says59) <- noticeOf "WITHIN 59"
      (advice59, says59) `shouldBe` (LestPrinted (byHand "59"), False)
      verdicts (byHand "59") repairs `shouldReturn` [True, True, True, False, True, True, True]
      -- 60 and 80: only the heading, and the LEST written by hand there is a duty nobody can perform
      for_ ["60", "80"] \ t -> do
        (advice, heading, says) <- noticeOf ("WITHIN " <> t)
        (advice, says) `shouldBe` (LestTooLate, True)
        verdicts (byHand t) repairs `shouldReturn` replicate 7 True
        -- the heading is what is offered: breached when nobody acts, and the repair by day 60 is taken
        verdicts [heading, "  PARTY Seller MUST deliver WITHIN 60"] (take 4 repairs) `shouldReturn` [True, False, False, False]
      -- AFTER counts into the time: 30 and 30 is 60
      (adviceAfter, _, saysAfter) <- noticeOf "AFTER 30 WITHIN 30"
      (adviceAfter, saysAfter) `shouldBe` (LestTooLate, True)
    it "says a LEST only of one duty with a plain WITHIN and nothing else, and then in words where the time of the permission is not a plain number" $ do
      let adviceOf body = do
            ns <- noticesOf body
            ms <- messagesOf "lint/exit-by-ror" body
            pure ([ n.lestAdvice | n@ExitByRor {} <- ns ], [ ("write the duty as" `T.isInfixOf` m, "OF THE ARMING" `T.isInfixOf` m) | m <- ms ])
          silent = ([NoLest], [(False, False)])
      -- a duty with a HENCE, an AFTER, a time that is worked out, no time, beside another side, or a permission as the other side
      adviceOf ["(PARTY Buyer MAY terminate WITHIN 20) ROR (PARTY Seller MUST deliver WITHIN 60 HENCE PARTY Buyer MUST pay WITHIN 5)"] `shouldReturn` silent
      adviceOf ["(PARTY Buyer MAY terminate WITHIN 20) ROR (PARTY Seller MUST deliver AFTER 3 WITHIN 60)"] `shouldReturn` silent
      adviceOf ["(PARTY Buyer MAY terminate WITHIN 20) ROR (PARTY Seller MUST deliver WITHIN (30 PLUS 30))"] `shouldReturn` silent
      adviceOf ["(PARTY Buyer MAY terminate WITHIN 20) ROR (PARTY Seller MUST deliver)"] `shouldReturn` silent
      adviceOf ["(PARTY Buyer MAY terminate WITHIN 20) ROR (PARTY Seller MUST deliver WITHIN 60) ROR (PARTY Seller MUST pay WITHIN 60)"] `shouldReturn` silent
      adviceOf ["(PARTY Buyer MAY terminate WITHIN 20) ROR (PARTY Seller MAY pay WITHIN 20 HENCE PARTY Seller MUST deliver WITHIN 60)"] `shouldReturn` silent
      -- a time of the permission that is not a plain number is not compared: the words add that the permission has to lapse first
      adviceOf ["(PARTY Buyer MAY terminate WITHIN (10 PLUS 10)) ROR (PARTY Seller MUST deliver WITHIN 60)"] `shouldReturn` ([LestInWords], [(True, True)])
      ms <- messagesOf "lint/exit-by-ror" ["(PARTY Buyer MAY terminate WITHIN (10 PLUS 10)) ROR (PARTY Seller MUST deliver WITHIN 60)"]
      [ "the permission has to lapse before the duty's last day" `T.isInfixOf` m | m <- ms ] `shouldBe` [True]
    it "does not join what the printer put over several lines where joining would change it, and says in words what to write" $ do
      let noticeOf body = do
            ns <- noticesOf body
            ms <- messagesOf "lint/exit-by-ror" body
            pure ([ (n.lestAdvice, n.heading) | n@ExitByRor {} <- ns ], ms)
      -- two spaces in a string of the duty: the LEST printed would hold another string
      (ns, ms) <- noticeOf ["(PARTY Buyer MAY terminate WITHIN 20) ROR (PARTY Seller MUST deliver PROVIDED \"a  b\" EQUALS \"a  b\" WITHIN 60)"]
      ns `shouldBe` [(LestInWords, Just "UNTIL PARTY Buyer DOES terminate WITHIN 20")]
      [ "write the duty as the LEST of the permission" `T.isInfixOf` m | m <- ms ] `shouldBe` [True]
      -- two spaces in a string of the permission, or a LET with two bindings in its time: no heading printed
      -- the notice quotes the permission with its string as it is written
      quoted <- noticesOf ["(PARTY Buyer MAY terminate PROVIDED \"a  b\" EQUALS \"a  b\" WITHIN 20) ROR (PARTY Seller MUST deliver WITHIN 60)"]
      [ "\"a  b\"" `T.isInfixOf` n.exit | n@ExitByRor {} <- quoted ] `shouldBe` [True]
      let lead = "(PARTY Buyer MAY terminate WITHIN (LET "
          pad = T.replicate (T.length lead - 4) " "
      for_ [ ["(PARTY Buyer MAY terminate PROVIDED \"a  b\" EQUALS \"a  b\" WITHIN 20) ROR (PARTY Seller MUST deliver WITHIN 60)"]
           , [lead <> "x MEANS 10", pad <> "    y MEANS 5", pad <> "IN x + y)) ROR (PARTY Seller MUST deliver WITHIN 60)"] ] \ body -> do
        (ns', ms') <- noticeOf body
        [ h | (_, h) <- ns' ] `shouldBe` [Nothing]
        [ ("write the permission as a heading over the other side" `T.isInfixOf` m, "UNTIL PARTY" `T.isInfixOf` m) | m <- ms' ] `shouldBe` [(True, False)]
    it "says that the other side goes indented under the heading, and that only the ways printed are the ways" $ do
      ms <- messagesOf "lint/exit-by-ror" (ror "WITHIN 20")
      [ ("with the other side indented under it" `T.isInfixOf` m, "in one of the ways below" `T.isInfixOf` m) | m <- ms ] `shouldBe` [(True, True)]
      alone <- messagesOf "lint/exit-by-ror" (ror "WITHIN 60")
      [ ("write each of them this way" `T.isInfixOf` m, "one of the ways" `T.isInfixOf` m) | m <- alone ] `shouldBe` [(True, False)]
    it "prints a heading on one line, whatever the time is written over" $ do
      let timed t = ["(PARTY Buyer MAY terminate WITHIN " <> t <> ") ROR (PARTY Seller MUST deliver WITHIN 60)"]
      for_ [ "(LET z BE 20 IN z)", "(BRANCH IF 1 > 2 THEN 5 OTHERWISE 20)", "(z WHERE z MEANS 20)" ] \ t -> do
        (_, heading) <- formsOf (timed t)
        T.any (== '\n') heading `shouldBe` False
        -- pasted over the duty it runs: breached when nobody acts, and ended by the act in time
        verdicts [heading, "  PARTY Seller MUST deliver WITHIN 60"] [[], ["PARTY Buyer DOES terminate AT 10"]] `shouldReturn` [True, False]
    it "says that every permission in the ROR that can lapse has the effect, and that the heading is not the only way" $ do
      ms <- messagesOf "lint/exit-by-ror" (ror "WITHIN 20")
      [ ( "A permission with a time and no LEST of its own that is another side of this ROR has this effect too" `T.isInfixOf` m
        , "begin only when the permission has lapsed" `T.isInfixOf` m
        , "doing the duty early counts" `T.isInfixOf` m
        , "a duty that nobody ends" `T.isInfixOf` m )
        | m <- ms ] `shouldBe` [(True, True, True, False)]
    it "says nothing where the permission has a LEST, which a lapse starts, or sits beside no duty" $ do
      kinds ["(PARTY Buyer MAY terminate WITHIN 20 LEST PARTY Seller MUST pay WITHIN 5) ROR (PARTY Seller MUST deliver WITHIN 60)"] `shouldReturn` []
      kinds ["(PARTY Buyer MAY terminate WITHIN 20) ROR (PARTY Seller MAY deliver WITHIN 60)"] `shouldReturn` []

  describe "the forms that the notice of an ROR left by a permission prints, pasted back" $ do
    -- the LEST form replaces the whole ROR, and the heading replaces it too, with the other side
    -- indented under it: the module must then check with no error
    for_ [ "jl4/examples/ok/exit-by-ror-with-a-date.l4", "jl4/examples/ok/norm-log/read-after-a-choice-settled.l4", "jl4-core/test/golden/endings-cases.l4" ] \ path ->
      it ("leave " <> path <> " with no error") $ do
        src <- repoFile path
        r <- checkedText src
        let ns = [ n | MkCheckErrorWithContext {kind = CheckWarning (EndingRemark n@ExitByRor {})} <- r.tcdErrors ]
        failures <- for (concatMap (pastes src) ns) \ (what, new) -> do
          errs <- errorsOfText new
          pure [ what <> ": " <> e | e <- take 1 errs ]
        concat failures `shouldBe` []
        -- the check is not vacuous
        length (concatMap (pastes src) ns) `shouldSatisfy` (> 0)
    it "agrees with the README, whose examples check with no error" $ do
      readme <- repoFile "doc/reference/errors/README.md"
      let section = takeWhile (not . ("#### " `T.isPrefixOf`)) (drop 1 (dropWhile (/= "#### A permission with a time") (T.lines readme)))
          blocks = fencedBlocks section
          declares = filter ("DECLARE " `T.isPrefixOf`) (concat (take 1 blocks))
          whole b = T.unlines (if any ("DECLARE " `T.isPrefixOf`) b then b else declares <> [""] <> b)
          bodyOf b = map (T.drop 2) (drop 1 (dropWhile (not . ("MEANS" `T.isSuffixOf`)) b))
      length blocks `shouldSatisfy` (>= 3)
      for_ (take 3 blocks) \ b -> errorsOfText (whole b) `shouldReturn` []
      case blocks of
        original : lestBlock : headingBlock : _ -> do
          r <- checkedText (whole original)
          case [ n | MkCheckErrorWithContext {kind = CheckWarning (EndingRemark n@ExitByRor {})} <- r.tcdErrors ] of
            [n] -> do
              (case n.lestAdvice of { LestPrinted ls -> Just ls; _ -> Nothing }) `shouldBe` Just (bodyOf lestBlock)
              fmap (: []) n.heading `shouldBe` Just (take 1 (bodyOf headingBlock))
            other -> expectationFailure ("expected one notice, got " <> show (length other))
        _ -> expectationFailure "expected the three examples"

  describe "the clause that is to stand beside a part that can be ended" $ do
    let sale = ["UNTIL PARTY Buyer DOES terminate", "  PARTY Seller MUST deliver WITHIN 10 HENCE PARTY Buyer MUST pay WITHIN 30"]
        plain = ["PARTY Seller MUST deliver WITHIN 10 HENCE PARTY Buyer MUST pay WITHIN 30"]
        pasted clause = ["(UNTIL PARTY Buyer DOES terminate", "   PARTY Seller MUST deliver WITHIN 10)", "RAND " <> clause]
        besideOf body = do
          ns <- noticesOf body
          case [ n.beside | n@PerformanceUnpaid {} <- ns ] of
            [b] -> pure b
            other -> fail ("expected one clause, got " <> show other)
        answerOf body events = fst <$> answers body (events <> ["(WAITUNTIL 100)"])
        isBreach = ("DEONTIC BREACHED" `T.isPrefixOf`)
    it "gives the same answer for the duty when it is not done as the duty gives without the part" $ do
      clause <- besideOf sale
      answerOf plain [] >>= (`shouldSatisfy` isBreach)
      answerOf (pasted clause) [] >>= (`shouldSatisfy` isBreach)
      -- the duty was done and the price was not: a breach, here and there
      answerOf plain ["PARTY Seller DOES deliver AT 5"] >>= (`shouldSatisfy` isBreach)
      answerOf (pasted clause) ["PARTY Seller DOES deliver AT 5"] >>= (`shouldSatisfy` isBreach)
      answerOf (pasted clause) ["PARTY Seller DOES deliver AT 5", "PARTY Buyer DOES pay AT 20"] `shouldReturn` "FULFILLED"
    it "keeps the price when the part is ended after the duty is done, and drops the duty when it is ended before and not done after" $ do
      clause <- besideOf sale
      -- without the clause, the ending drops the price
      answerOf sale ["PARTY Seller DOES deliver AT 5", "PARTY Buyer DOES terminate AT 8"] `shouldReturn` "FULFILLED"
      answerOf (pasted clause) ["PARTY Seller DOES deliver AT 5", "PARTY Buyer DOES terminate AT 8"] >>= (`shouldSatisfy` isBreach)
      -- an ending before the duty is done drops the duty, with the clause as without it, if the duty is not then done
      answerOf sale ["PARTY Buyer DOES terminate AT 3"] `shouldReturn` "FULFILLED"
      answerOf (pasted clause) ["PARTY Buyer DOES terminate AT 3"] `shouldReturn` "FULFILLED"
      -- the clause is not ended with the part: the duty done after the ending, inside the clause's own time, makes the price owed
      answerOf sale ["PARTY Buyer DOES terminate AT 3", "PARTY Seller DOES deliver AT 5"] `shouldReturn` "FULFILLED"
      answerOf (pasted clause) ["PARTY Buyer DOES terminate AT 3", "PARTY Seller DOES deliver AT 5"] >>= (`shouldSatisfy` isBreach)
    it "waits with a MAY, because a MUST beside the part is owed after the part has ended" $ do
      clause <- besideOf sale
      T.isPrefixOf "PARTY Seller MAY deliver" clause `shouldBe` True
      let must = "PARTY Seller MUST" <> T.drop (T.length "PARTY Seller MAY") clause
      answerOf (pasted must) ["PARTY Buyer DOES terminate AT 3"] >>= (`shouldSatisfy` isBreach)
      ms <- messagesOf "lint/ending-drops-a-duty" sale
      [ "a MUST beside the part would still be owed when the part has ended" `T.isInfixOf` m | m <- ms ] `shouldBe` [True]
    it "says of a duty that is a side of an ROR that the clause is not, and what that changes" $ do
      let viaRor = ["UNTIL PARTY Buyer DOES terminate", "  (PARTY Seller MUST deliver WITHIN 10 HENCE PARTY Buyer MUST pay WITHIN 30) ROR (PARTY Seller MUST pay WITHIN 20)"]
          ror = ["(PARTY Seller MUST deliver WITHIN 10 HENCE PARTY Buyer MUST pay WITHIN 30) ROR (PARTY Seller MUST pay WITHIN 20)"]
          pastedRor clause = ["(UNTIL PARTY Buyer DOES terminate", "   (PARTY Seller MUST deliver WITHIN 10) ROR (PARTY Seller MUST pay WITHIN 20))", "RAND " <> clause]
          events = ["PARTY Seller DOES deliver AT 5", "PARTY Seller DOES pay AT 8"]
      ns <- noticesOf viaRor
      [ n.ofAnOr | n@PerformanceUnpaid {} <- ns ] `shouldBe` [True]
      plainNs <- noticesOf sale
      [ n.ofAnOr | n@PerformanceUnpaid {} <- plainNs ] `shouldBe` [False]
      clause <- besideOf viaRor
      -- the other side done after the duty settles the ROR, and the price goes with it; beside the part, it does not
      answerOf ror events `shouldReturn` "FULFILLED"
      answerOf (pastedRor clause) events >>= (`shouldSatisfy` isBreach)
      ms <- messagesOf "lint/ending-drops-a-duty" viaRor
      [ ("is a side of an ROR, and the clause is not" `T.isInfixOf` m, "the duty shown above goes with it" `T.isInfixOf` m, "whatever the other side does" `T.isInfixOf` m, "the price" `T.isInfixOf` m) | m <- ms ]
        `shouldBe` [(True, True, True, False)]
      plainMs <- messagesOf "lint/ending-drops-a-duty" sale
      [ "side of an ROR" `T.isInfixOf` m | m <- plainMs ] `shouldBe` [False]

  describe "a LEST with no WITHIN" $ do
    it "is out of reach under UNTIL" $
      kinds ["UNTIL PARTY Buyer DOES terminate", "  undated"] `shouldReturn` ["lint/lest-without-deadline"]
    it "is reached on the last day of an EXPIRES, written there or by name" $ do
      kinds ["EXPIRES ON 90", "  PARTY Seller MUST deliver LEST BREACH BY Seller"] `shouldReturn` ["lint/lest-without-deadline" | False]
      kinds ["EXPIRES ON 90", "  undated"] `shouldReturn` []
    it "is out of reach in a remedy, which the last day does not touch" $ do
      -- the module has one that nothing reaches, in `undated`
      unreached ["EXPIRES ON 90", "  PARTY Seller MUST deliver LEST BREACH BY Seller"] `shouldReturn` 1
      unreached ["EXPIRES ON 90", "  PARTY Seller MUST deliver LEST PARTY Seller MUST pay LEST BREACH BY Seller"] `shouldReturn` 2
      unreached ["EXPIRES ON 90", "  undated"] `shouldReturn` 0
      unreached ["EXPIRES ON 90", "  PARTY Seller MUST deliver LEST undated"] `shouldReturn` 1

  describe "a duty due after the last day" $ do
    let late = "lint/duty-after-the-last-day"
    it "warns of a duty alone, and of a side of an ROR, and names the duty, its time and the last day" $ do
      alone <- noticesOf ["EXPIRES ON 10", "  PARTY Seller MUST deliver WITHIN 15"]
      [ (n.duty, n.due, n.lastDay, n.ofAnOr) | n@DutyAfterLastDay {} <- alone ]
        `shouldBe` [("PARTY Seller MUST deliver WITHIN 15", "WITHIN 15", "EXPIRES ON 10", False)]
      sides <- noticesOf ["EXPIRES ON 10", "  (PARTY Seller MUST deliver WITHIN 15) ROR (PARTY Buyer MUST pay WITHIN 8)"]
      [ (n.duty, n.ofAnOr) | n@DutyAfterLastDay {} <- sides ] `shouldBe` [("PARTY Seller MUST deliver WITHIN 15", True)]
    it "is a warning, and the file has no error" $ do
      r <- withoutErrors ["EXPIRES ON 10", "  PARTY Seller MUST deliver WITHIN 15"]
      [ severity e | e <- r.tcdErrors, checkErrorCode e.kind == late ] `shouldBe` [SWarn]
    it "counts EXPIRES AFTER from the start of the term, as WITHIN does" $ do
      kinds ["EXPIRES AFTER 10", "  PARTY Seller MUST deliver WITHIN 15"] `shouldReturn` [late]
      kinds ["EXPIRES AFTER 10", "  PARTY Seller MUST deliver WITHIN 10"] `shouldReturn` []
    it "follows the name of a rule, and says it once however many parts reach it" $ do
      kinds ["EXPIRES ON 10", "  deposit"] `shouldReturn` [late]
      kinds ["EXPIRES ON 10", "  deposit", "", "#GIVETH A DEONTIC Party Act", "#other MEANS", "#  EXPIRES ON 5", "#    deposit"] `shouldReturn` [late]
      kinds ["EXPIRES ON 10", "  (deposit) ROR (PARTY Buyer MUST pay WITHIN 8)"] `shouldReturn` [late]
    it "names the earliest of several last days" $ do
      ns <- noticesOf ["EXPIRES ON 20", "EXPIRES ON 12", "  PARTY Seller MUST deliver WITHIN 15"]
      [ n.lastDay | n@DutyAfterLastDay {} <- ns ] `shouldBe` ["EXPIRES ON 12"]
    it "says nothing of a duty due on the last day or before it" $ do
      kinds ["EXPIRES ON 10", "  PARTY Seller MUST deliver WITHIN 10"] `shouldReturn` []
      kinds ["EXPIRES ON 10", "  (PARTY Seller MUST deliver WITHIN 8) ROR (PARTY Buyer MUST pay WITHIN 10)"] `shouldReturn` []
    it "says nothing of a duty written after the term, or beside it" $ do
      kinds ["EXPIRES ON 10", "  PARTY Seller MUST deliver WITHIN 5", "HENCE PARTY Buyer MUST pay WITHIN 30"] `shouldReturn` []
      kinds ["(EXPIRES ON 10", "   PARTY Seller MUST deliver WITHIN 5)", "RAND PARTY Buyer MUST pay WITHIN 30"] `shouldReturn` []
    it "says nothing where a notice names the last day" $
      kinds ["EXPIRES ON end", "  WHEN PARTY Buyer DOES `give notice` end", "    PARTY Seller MUST deliver WITHIN 60"] `shouldReturn` []
    it "says nothing of a duty that does not start with the term, or whose time counts from somewhere else" $ do
      -- the HENCE of a duty is another warning's, the dropped price
      let ofThis = fmap (filter (== late)) . kinds
      ofThis ["EXPIRES ON 10", "  PARTY Seller MUST deliver WITHIN 15 OF THE ARMING"] `shouldReturn` []
      ofThis ["EXPIRES ON 10", "  PARTY Seller MUST deliver WITHIN 5", "    HENCE PARTY Buyer MUST pay WITHIN 15"] `shouldReturn` []
      -- a window that opens after the last day, with no time of its own, is another question
      ofThis ["EXPIRES ON 10", "  PARTY Seller MUST deliver AFTER 12"] `shouldReturn` []
    it "adds an AFTER to the WITHIN that counts from it, and says both" $ do
      let ofThis = fmap (filter (== late)) . kinds
      late' <- noticesOf ["EXPIRES ON 10", "  PARTY Seller MUST deliver AFTER 6 WITHIN 5"]
      [ (n.due, n.lastDay) | n@DutyAfterLastDay {} <- late' ] `shouldBe` [("AFTER 6 WITHIN 5", "EXPIRES ON 10")]
      side <- noticesOf ["EXPIRES ON 10", "  (PARTY Seller MUST deliver AFTER 3 WITHIN 15) ROR (PARTY Buyer MUST pay WITHIN 8)"]
      [ (n.due, n.ofAnOr) | n@DutyAfterLastDay {} <- side ] `shouldBe` [("AFTER 3 WITHIN 15", True)]
      ofThis ["EXPIRES ON 10", "  PARTY Seller MUST deliver AFTER 5 WITHIN 5"] `shouldReturn` []
      ofThis ["EXPIRES ON 10", "  (PARTY Seller MUST deliver AFTER 3 WITHIN 5) ROR (PARTY Buyer MUST pay WITHIN 8)"] `shouldReturn` []
      ofThis ["EXPIRES ON 10", "  PARTY Seller MUST deliver AFTER 3 WITHIN 15 OF THE ARMING"] `shouldReturn` []
    it "says the last day as it is written, and is late from the day after it" $ do
      ns <- noticesOf ["EXPIRES AFTER 10", "  PARTY Seller MUST deliver WITHIN 11"]
      [ (n.due, n.lastDay) | n@DutyAfterLastDay {} <- ns ] `shouldBe` [("WITHIN 11", "EXPIRES AFTER 10")]
      kinds ["EXPIRES ON 10", "  PARTY Seller MUST deliver WITHIN 11"] `shouldReturn` [late]
      kinds ["EXPIRES ON 10", "  PARTY Seller MUST deliver WITHIN 10"] `shouldReturn` []
    it "reads a part inside the part, whose duties start with the term as well" $ do
      let ofThis = fmap (filter (== late)) . kinds
          lastDays body = (\ ns -> [ n.lastDay | n@DutyAfterLastDay {} <- ns ]) <$> noticesOf body
      ofThis ["EXPIRES ON 10", "  UNTIL PARTY Buyer DOES terminate", "    PARTY Seller MUST deliver WITHIN 15"] `shouldReturn` [late]
      ofThis ["EXPIRES ON 10", "  UNTIL PARTY Buyer DOES terminate", "    PARTY Seller MUST deliver WITHIN 8"] `shouldReturn` []
      ofThis ["EXPIRES ON 10", "  UNTIL PARTY Buyer DOES terminate", "    (PARTY Seller MUST deliver WITHIN 15) ROR (PARTY Buyer MUST pay WITHIN 8)"] `shouldReturn` [late]
      -- a longer last day inside does not save the duty
      lastDays ["EXPIRES ON 10", "  EXPIRES ON 20", "    PARTY Seller MUST deliver WITHIN 15"] `shouldReturn` ["EXPIRES ON 10"]
      -- a shorter one inside cuts it off first
      lastDays ["EXPIRES ON 20", "  EXPIRES ON 10", "    PARTY Seller MUST deliver WITHIN 15"] `shouldReturn` ["EXPIRES ON 10"]
      -- both reach it, and the earlier is named, once
      lastDays ["EXPIRES ON 10", "  EXPIRES ON 5", "    PARTY Seller MUST deliver WITHIN 15"] `shouldReturn` ["EXPIRES ON 5"]
      lastDays ["EXPIRES ON 5", "  EXPIRES ON 10", "    PARTY Seller MUST deliver WITHIN 15"] `shouldReturn` ["EXPIRES ON 5"]
    describe "a duty with others, which starts with the term as it does alone" $ do
      -- what is said of each late duty: the duty, its time, the last day, whether it is a whole side of an ROR
      let said body = (\ ns -> [ (n.duty, n.due, n.lastDay, n.ofAnOr) | n@DutyAfterLastDay {} <- ns ]) <$> noticesOf body
          -- the words of each warning, so that the wording is tested too
          words' body = do
            r <- withoutErrors body
            pure [ fst (T.breakOn ": " (T.strip l)) | e <- r.tcdErrors, checkErrorCode e.kind == late, l <- prettyCheckErrorWithContext e, "is due after the last day" `T.isInfixOf` l ]
          silent body = fmap (filter (== late)) (kinds body) `shouldReturn` []
          theTerm = ["EXPIRES ON 10"]
          lateOne = ("PARTY Seller MUST deliver WITHIN 15", "WITHIN 15", "EXPIRES ON 10", False)
      it "reads each member of a RAND, and only the late one speaks" $ do
        said (theTerm <> ["  (PARTY Seller MUST deliver WITHIN 15) RAND (PARTY Buyer MUST pay WITHIN 8)"]) `shouldReturn` [lateOne]
        said (theTerm <> ["  (PARTY Seller MUST deliver WITHIN 8) RAND (PARTY Buyer MUST pay WITHIN 15)"])
          `shouldReturn` [("PARTY Buyer MUST pay WITHIN 15", "WITHIN 15", "EXPIRES ON 10", False)]
        fmap (map (\ (d, _, _, _) -> d)) (said (theTerm <> ["  (PARTY Seller MUST deliver WITHIN 15) RAND (PARTY Buyer MUST pay WITHIN 20)"]))
          `shouldReturn` ["PARTY Seller MUST deliver WITHIN 15", "PARTY Buyer MUST pay WITHIN 20"]
        said (theTerm <> ["  (PARTY Seller MUST deliver WITHIN 8) RAND (PARTY Buyer MUST pay WITHIN 9)"]) `shouldReturn` []
        words' (theTerm <> ["  (PARTY Seller MUST deliver WITHIN 15) RAND (PARTY Buyer MUST pay WITHIN 8)"])
          `shouldReturn` ["This duty is due after the last day of the term"]
      it "reads a RAND inside a RAND, one through a name, and one that is an ending of its own" $ do
        said (theTerm <> ["  ((PARTY Buyer MUST pay WITHIN 8) RAND (PARTY Seller MUST deliver WITHIN 15)) RAND (PARTY Buyer MUST pay WITHIN 9)"])
          `shouldReturn` [lateOne]
        fmap (map (\ (d, _, _, _) -> d)) (said (theTerm <> ["  (deposit) RAND (PARTY Buyer MUST pay WITHIN 8)"])) `shouldReturn` ["PARTY Seller MUST pay WITHIN 30"]
        let inner = ["", "#GIVETH A DEONTIC Party Act", "#inner MEANS", "#  EXPIRES ON 20", "#    PARTY Seller MUST deliver WITHIN 15"]
        said (theTerm <> ["  (inner) RAND (PARTY Buyer MUST pay WITHIN 8)"] <> inner) `shouldReturn` [lateOne]
      it "reads each branch of an IF and each arm of a CONSIDER" $ do
        said (theTerm <> ["  IF TRUE THEN (PARTY Seller MUST deliver WITHIN 15) ELSE (PARTY Buyer MUST pay WITHIN 8)"]) `shouldReturn` [lateOne]
        said (theTerm <> ["  IF TRUE THEN (PARTY Seller MUST deliver WITHIN 8) ELSE (PARTY Seller MUST deliver WITHIN 15)"]) `shouldReturn` [lateOne]
        said (theTerm <> ["  IF TRUE THEN (PARTY Seller MUST deliver WITHIN 8) ELSE (PARTY Buyer MUST pay WITHIN 9)"]) `shouldReturn` []
        let arms late' = ["deposit", "#GIVEN owed IS A LIST OF NUMBER", "#GIVETH A DEONTIC Party Act", "#picked MEANS", "#  EXPIRES ON 10", "#    CONSIDER owed", "#      WHEN EMPTY THEN PARTY Buyer MUST pay WITHIN 8", "#      WHEN d FOLLOWED BY rest THEN PARTY Seller MUST deliver WITHIN " <> late']
        said (arms "15") `shouldReturn` [lateOne]
        said (arms "9") `shouldReturn` []
        words' (arms "15") `shouldReturn` ["This duty is due after the last day of the term"]
      it "reads each duty of a side of an ROR that is several, as a duty, and a side that is one as a side" $ do
        said (theTerm <> ["  ((PARTY Seller MUST deliver WITHIN 15) RAND (PARTY Buyer MUST pay WITHIN 8)) ROR (PARTY Buyer MUST pay WITHIN 8)"])
          `shouldReturn` [lateOne]
        words' (theTerm <> ["  ((PARTY Seller MUST deliver WITHIN 15) RAND (PARTY Buyer MUST pay WITHIN 8)) ROR (PARTY Buyer MUST pay WITHIN 8)"])
          `shouldReturn` ["This duty is due after the last day of the term"]
        said (theTerm <> ["  ((PARTY Seller MUST deliver WITHIN 8) RAND (PARTY Buyer MUST pay WITHIN 9)) ROR (PARTY Buyer MUST pay WITHIN 8)"]) `shouldReturn` []
        -- one side of each kind: the whole side is a side, and each duty of the other is a duty
        said (theTerm <> ["  ((PARTY Seller MUST deliver WITHIN 15) RAND (PARTY Buyer MUST pay WITHIN 8)) ROR (PARTY Buyer MUST pay WITHIN 20)"])
          `shouldReturn` [lateOne, ("PARTY Buyer MUST pay WITHIN 20", "WITHIN 20", "EXPIRES ON 10", True)]
        words' (theTerm <> ["  ((PARTY Seller MUST deliver WITHIN 15) RAND (PARTY Buyer MUST pay WITHIN 8)) ROR (PARTY Buyer MUST pay WITHIN 20)"])
          `shouldReturn` ["This duty is due after the last day of the term", "This side of an ROR is due after the last day of the term"]
      it "says a duty once, and as a duty, when a rule is reached both alone and as a side" $ do
        let both = ["", "#GIVETH A DEONTIC Party Act", "#d1 MEANS PARTY Seller MUST deliver WITHIN 15", "", "#GIVETH A DEONTIC Party Act", "#d2 MEANS (d1) ROR (PARTY Buyer MUST pay WITHIN 8)"]
        said (["EXPIRES ON 10", "  (d1) RAND (d2)"] <> both)
          `shouldReturn` [lateOne]
      it "reads a duty of EVERY that has no ONCE line, and not one that has" $ do
        said (theTerm <> ["  EVERY l IN (LIST Buyer) MUST pay WITHIN 15"])
          `shouldReturn` [("EVERY l IN (LIST Buyer) MUST pay WITHIN 15", "WITHIN 15", "EXPIRES ON 10", False)]
        said (theTerm <> ["  EVERY l IN (LIST Buyer) MUST pay WITHIN 8"]) `shouldReturn` []
        said (theTerm <> ["  (EVERY l IN (LIST Buyer) MUST pay WITHIN 15) RAND (PARTY Seller MUST deliver WITHIN 8)"])
          `shouldReturn` [("EVERY l IN (LIST Buyer) MUST pay WITHIN 15", "WITHIN 15", "EXPIRES ON 10", False)]
        said (theTerm <> ["  EVERY l IN (LIST Buyer) MUST pay WITHIN 15 ONCE ALL HAVE HENCE FULFILLED"]) `shouldReturn` []
      it "says nothing of what starts after the term starts, or is not inside it" $ do
        -- after a HENCE, and in a LEST
        silent (theTerm <> ["  PARTY Seller MUST deliver WITHIN 5", "    HENCE (PARTY Buyer MUST pay WITHIN 15) RAND (PARTY Seller MUST deliver WITHIN 20)"])
        silent (theTerm <> ["  PARTY Seller MUST deliver WITHIN 5", "    HENCE IF TRUE THEN (PARTY Buyer MUST pay WITHIN 15) ELSE (PARTY Seller MUST deliver WITHIN 20)"])
        silent (theTerm <> ["  PARTY Seller MUST deliver WITHIN 5", "    LEST (PARTY Buyer MUST pay WITHIN 15) RAND (PARTY Seller MUST deliver WITHIN 20)"])
        silent (theTerm <> ["  PARTY Seller MUST deliver WITHIN 5", "  HENCE (PARTY Buyer MUST pay WITHIN 15) RAND (PARTY Seller MUST deliver WITHIN 20)"])
        -- beside the term, not in it
        silent ["(EXPIRES ON 10", "   PARTY Seller MUST deliver WITHIN 5)", "RAND ((PARTY Buyer MUST pay WITHIN 30) RAND (PARTY Seller MUST deliver WITHIN 40))"]
      it "says nothing where the last day is set by a notice, where the time is a bare AFTER, or of a permission or a ban in them" $ do
        silent ["EXPIRES ON end", "  WHEN PARTY Buyer DOES `give notice` end", "    (PARTY Seller MUST deliver WITHIN 60) RAND (PARTY Buyer MUST pay WITHIN 70)"]
        silent (theTerm <> ["  (PARTY Seller MUST deliver AFTER 12) RAND (PARTY Buyer MUST pay WITHIN 8)"])
        silent (theTerm <> ["  (PARTY Seller MAY deliver WITHIN 15) RAND (PARTY Buyer MUST pay WITHIN 8)"])
        silent (theTerm <> ["  (PARTY Seller SHANT leak WITHIN 15) RAND (PARTY Buyer MUST pay WITHIN 8)"])
        silent (theTerm <> ["  IF TRUE THEN (PARTY Seller MAY deliver WITHIN 15) ELSE (PARTY Seller SHANT leak WITHIN 15)"])
        silent (theTerm <> ["  ((PARTY Seller MAY deliver WITHIN 15) RAND (PARTY Buyer MUST pay WITHIN 8)) ROR (PARTY Buyer MUST pay WITHIN 8)"])
      describe "a rule that ends in a WHERE, or holds a LET, and the other forms that can hold a duty" $ do
        let whereRule t = ["", "#GIVETH A DEONTIC Party Act", "#`rent where` MEANS PARTY who MUST deliver WITHIN " <> t, "#  WHERE who MEANS Seller"]
            letRule t = ["", "#GIVETH A DEONTIC Party Act", "#`rent let` MEANS", "#  LET who MEANS Seller IN PARTY who MUST deliver WITHIN " <> t]
            severalWhere = ["", "#GIVETH A DEONTIC Party Act", "#`several where` MEANS ((PARTY who MUST deliver WITHIN 15) RAND (PARTY Buyer MUST pay WITHIN 8))", "#  WHERE who MEANS Seller"]
            lateWho = ("PARTY who MUST deliver WITHIN 15", "WITHIN 15", "EXPIRES ON 10", False)
            duty' = "This duty is due after the last day of the term"
            side' = "This side of an ROR is due after the last day of the term"
        forM_ [("WHERE", "`rent where`", whereRule), ("LET", "`rent let`", letRule)] \ (form, name, rule) -> do
          it ("reads a duty in a rule with a " <> form <> ", alone, in a RAND and as a side of an ROR") $ do
            said (theTerm <> ["  (" <> name <> ")"] <> rule "15") `shouldReturn` [lateWho]
            words' (theTerm <> ["  (" <> name <> ")"] <> rule "15") `shouldReturn` [duty']
            said (theTerm <> ["  (" <> name <> ") RAND (PARTY Buyer MUST pay WITHIN 8)"] <> rule "15") `shouldReturn` [lateWho]
            words' (theTerm <> ["  (" <> name <> ") RAND (PARTY Buyer MUST pay WITHIN 8)"] <> rule "15") `shouldReturn` [duty']
            -- a side that is one duty is a side
            said (theTerm <> ["  (" <> name <> ") ROR (PARTY Buyer MUST pay WITHIN 8)"] <> rule "15")
              `shouldReturn` [("PARTY who MUST deliver WITHIN 15", "WITHIN 15", "EXPIRES ON 10", True)]
            words' (theTerm <> ["  (" <> name <> ") ROR (PARTY Buyer MUST pay WITHIN 8)"] <> rule "15") `shouldReturn` [side']
          it ("says nothing of a duty in a rule with a " <> form <> " that is on time, follows a HENCE or stands in a LEST") $ do
            silent (theTerm <> ["  (" <> name <> ")"] <> rule "8")
            silent (theTerm <> ["  (" <> name <> ") RAND (PARTY Buyer MUST pay WITHIN 8)"] <> rule "10")
            silent (theTerm <> ["  PARTY Seller MUST deliver WITHIN 5", "    HENCE (" <> name <> ")"] <> rule "15")
            silent (theTerm <> ["  PARTY Seller MUST deliver WITHIN 5", "    LEST (" <> name <> ")"] <> rule "15")
        it "reads a LET written in the term, and a side of an ROR that is several duties under a WHERE, as duties" $ do
          said (theTerm <> ["  LET who MEANS Seller IN PARTY who MUST deliver WITHIN 15"]) `shouldReturn` [lateWho]
          said (theTerm <> ["  (`several where`) ROR (PARTY Buyer MUST pay WITHIN 8)"] <> severalWhere) `shouldReturn` [lateWho]
          words' (theTerm <> ["  (`several where`) ROR (PARTY Buyer MUST pay WITHIN 8)"] <> severalWhere) `shouldReturn` [duty']
        it "reads a duty in a rule that is called with its inputs named, and not when it is on time" $ do
          let named t = [ "", "#GIVEN who IS A Party", "#GIVETH A DEONTIC Party Act", "#`rent for` MEANS PARTY who MUST deliver WITHIN " <> t ]
          said (theTerm <> ["  `rent for` WITH who IS Seller"] <> named "15")
            `shouldReturn` [("PARTY who MUST deliver WITHIN 15", "WITHIN 15", "EXPIRES ON 10", False)]
          silent (theTerm <> ["  `rent for` WITH who IS Seller"] <> named "8")
        it "says nothing of a duty that is handed to a rule as an input, which is not followed" $
          silent (theTerm <> ["  `pass it on` (PARTY Seller MUST deliver WITHIN 15)", "", "#GIVEN c IS A DEONTIC Party Act", "#GIVETH A DEONTIC Party Act", "#`pass it on` MEANS c"])
        it "reads what follows a RECORD with a HENCE, which starts at once, and not a RECORD with nothing after it" $ do
          said (theTerm <> ["  RECORD `a` IS TRUE", "  HENCE PARTY Seller MUST deliver WITHIN 15"]) `shouldReturn` [lateOne]
          silent (theTerm <> ["  RECORD `a` IS TRUE", "  HENCE PARTY Seller MUST deliver WITHIN 8"])
        it "reads a time or a last day that is the name of a number, and not one that is worked out or waits for an input" $ do
          let numbers = [ "", "#`rent days` MEANS 15", "", "#`the same days` MEANS `rent days`", "", "#`last day` MEANS 10"
                        , "", "#`fifteen` MEANS 10 + 5", "", "#GIVEN n IS A NUMBER", "#GIVETH A NUMBER", "#`days of` n MEANS n" ]
          said (theTerm <> ["  PARTY Seller MUST deliver WITHIN `rent days`"] <> numbers)
            `shouldReturn` [("PARTY Seller MUST deliver WITHIN `rent days`", "WITHIN `rent days`", "EXPIRES ON 10", False)]
          said (theTerm <> ["  PARTY Seller MUST deliver WITHIN `the same days`"] <> numbers)
            `shouldReturn` [("PARTY Seller MUST deliver WITHIN `the same days`", "WITHIN `the same days`", "EXPIRES ON 10", False)]
          said (["EXPIRES ON `last day`", "  PARTY Seller MUST deliver WITHIN 15"] <> numbers)
            `shouldReturn` [("PARTY Seller MUST deliver WITHIN 15", "WITHIN 15", "EXPIRES ON `last day`", False)]
          said (["EXPIRES ON `last day`", "  PARTY Seller MUST deliver WITHIN `rent days`"] <> numbers)
            `shouldReturn` [("PARTY Seller MUST deliver WITHIN `rent days`", "WITHIN `rent days`", "EXPIRES ON `last day`", False)]
          said (theTerm <> ["  PARTY Seller MUST deliver AFTER 6 WITHIN `last day`"] <> numbers)
            `shouldReturn` [("PARTY Seller MUST deliver AFTER 6 WITHIN `last day`", "AFTER 6 WITHIN `last day`", "EXPIRES ON 10", False)]
          -- the name of a number that is not late, one that is worked out, and one that waits for an input
          silent (theTerm <> ["  PARTY Seller MUST deliver WITHIN `last day`"] <> numbers)
          silent (theTerm <> ["  PARTY Seller MUST deliver WITHIN `fifteen`"] <> numbers)
          silent (theTerm <> ["  PARTY Seller MUST deliver WITHIN (`days of` 15)"] <> numbers)
          silent (["EXPIRES ON `fifteen`", "  PARTY Seller MUST deliver WITHIN 20"] <> numbers)
        it "reads rules that share a rule, with a WHERE at each, in time that does not grow with the ways through them" $ do
          ns <- within 5 (noticesOf (["EXPIRES ON 10", "  (n0)"] <> sharedChainWith ["#  WHERE w MEANS 1"] 2 40 "PARTY Seller MUST deliver WITHIN 15"))
          length [ () | DutyAfterLastDay {} <- ns ] `shouldBe` 1
    it "says nothing of a permission or a ban, alone or as a side of an ROR" $ do
      let ofThis = fmap (filter (== late)) . kinds
      ofThis ["EXPIRES ON 10", "  PARTY Seller MAY deliver WITHIN 15"] `shouldReturn` []
      ofThis ["EXPIRES ON 10", "  PARTY Seller SHANT leak WITHIN 15"] `shouldReturn` []
      ofThis ["EXPIRES ON 10", "  (PARTY Seller MAY deliver WITHIN 15) ROR (PARTY Buyer MUST pay WITHIN 8)"] `shouldReturn` []
      ofThis ["EXPIRES ON 10", "  (PARTY Seller SHANT leak WITHIN 15) ROR (PARTY Buyer MUST pay WITHIN 8)"] `shouldReturn` []
      -- the same duty, as a duty, is warned of
      ofThis ["EXPIRES ON 10", "  PARTY Seller MUST deliver WITHIN 15"] `shouldReturn` [late]
    it "reads rules that share a rule many times over in time that does not grow with the ways through them" $ do
      -- n0 MEANS (n1) RAND (n1), n1 MEANS (n2) RAND (n2), and so on: 2 to the 40th ways through 41 rules
      ns <- within 5 (noticesOf (["EXPIRES ON 10", "  (n0)"] <> sharedChain 2 40 "PARTY Seller MUST deliver WITHIN 15"))
      length [ () | DutyAfterLastDay {} <- ns ] `shouldBe` 1
      -- three ways at each rule, 25 deep
      ns3 <- within 5 (noticesOf (["EXPIRES ON 10", "  (n0)"] <> sharedChain 3 25 "PARTY Seller MUST deliver WITHIN 15"))
      length [ () | DutyAfterLastDay {} <- ns3 ] `shouldBe` 1
      -- and the same chain, with the duty on time, is silent
      ontime <- within 5 (noticesOf (["EXPIRES ON 10", "  (n0)"] <> sharedChain 2 40 "PARTY Seller MUST deliver WITHIN 8"))
      length [ () | DutyAfterLastDay {} <- ontime ] `shouldBe` 0
    it "leaves what the file runs to as it was" $
      answers ["EXPIRES ON 10", "  PARTY Seller MUST deliver WITHIN 15"] ["(WAITUNTIL 40)"]
        `shouldReturn` ("FULFILLED", ["The last day, 10, is over. Ended unfinished: PARTY Seller MUST deliver, due by 15."])

  describe "a ban that ends with its part" $ do
    let named = "lint/ban-ends-with-the-term"
    it "is named once, with the ban, and says whether the part has a last day" $ do
      day <- noticesOf ["EXPIRES ON 90", "  PARTY Seller SHANT leak"]
      [ (n.ban, n.term) | n@BanEndsWithTerm {} <- day ] `shouldBe` [("PARTY Seller MUST NOT leak", True)]
      act <- noticesOf ["UNTIL PARTY Buyer DOES terminate", "  PARTY Seller SHANT leak"]
      [ (n.ban, n.term) | n@BanEndsWithTerm {} <- act ] `shouldBe` [("PARTY Seller MUST NOT leak", False)]
      notice' <- noticesOf ["EXPIRES ON end", "  WHEN PARTY Buyer DOES `give notice` end", "    PARTY Seller SHANT leak"]
      [ (n.ban, n.term) | n@BanEndsWithTerm {} <- notice' ] `shouldBe` [("PARTY Seller MUST NOT leak", True)]
    it "is information, and the file has no error" $ do
      r <- withoutErrors ["EXPIRES ON 90", "  PARTY Seller SHANT leak"]
      [ severity e | e <- r.tcdErrors, checkErrorCode e.kind == named ] `shouldBe` [SInfo]
    it "follows the names a part uses, and is said once however many parts reach the ban" $ do
      let banned = ["", "#GIVETH A DEONTIC Party Act", "#banned MEANS PARTY Seller SHANT leak"]
      kinds (["EXPIRES ON 90", "  banned"] <> banned) `shouldReturn` [named]
      kinds (["EXPIRES ON 90", "  banned", "", "#GIVETH A DEONTIC Party Act", "#other MEANS", "#  UNTIL PARTY Buyer DOES terminate", "#    banned"] <> banned) `shouldReturn` [named]
    it "names a ban that is in the HENCE of a duty of the part, and one of a part inside a part" $ do
      kinds ["EXPIRES ON 90", "  PARTY Seller MUST deliver WITHIN 5 HENCE PARTY Seller SHANT leak"] `shouldReturn` [named]
      kinds ["EXPIRES ON 90", "  UNTIL PARTY Buyer DOES terminate", "    PARTY Seller SHANT leak"] `shouldReturn` [named]
    it "says nothing of the shorthand SHANT UNTIL, which is there to end a ban" $ do
      kinds ["PARTY Seller SHANT leak UNTIL PARTY Buyer DOES terminate"] `shouldReturn` []
      kinds ["PARTY Seller SHANT leak", "  UNTIL PARTY Buyer DOES terminate", "  LEST BREACH BY Seller"] `shouldReturn` []
    it "says nothing of a ban that stands again after the part, in its HENCE or beside it" $ do
      kinds ["EXPIRES ON 90", "  PARTY Seller SHANT leak", "HENCE PARTY Seller SHANT leak WITHIN 1000"] `shouldReturn` []
      kinds ["(EXPIRES ON 90", "   PARTY Seller SHANT leak)", "RAND PARTY Seller SHANT leak"] `shouldReturn` []
      kinds ["(UNTIL PARTY Buyer DOES terminate", "   PARTY Seller SHANT leak)", "RAND banned", "", "#GIVETH A DEONTIC Party Act", "#banned MEANS PARTY Seller SHANT leak"] `shouldReturn` []
      kinds ["`the term` RAND banned", "", "#GIVETH A DEONTIC Party Act", "#`the term` MEANS", "#  EXPIRES ON 90", "#    PARTY Seller SHANT leak", "", "#GIVETH A DEONTIC Party Act", "#banned MEANS PARTY Seller SHANT leak"] `shouldReturn` []
    it "says nothing of a ban that stands beside the term in a rule called with its inputs named, and names one that is not the same" $ do
      let term = ["`the term` RAND (`banned for` WITH n IS 1)", "", "#GIVETH A DEONTIC Party Act", "#`the term` MEANS", "#  EXPIRES ON 90", "#    PARTY Seller SHANT leak"]
          banned a = ["", "#GIVEN n IS A NUMBER", "#GIVETH A DEONTIC Party Act", "#`banned for` MEANS PARTY Seller SHANT " <> a]
      kinds (term <> banned "leak") `shouldReturn` []
      kinds (term <> banned "deliver") `shouldReturn` [named]
    it "names a ban in each of two terms joined with RAND: a term that ends does not keep the other's ban" $ do
      let terms = ["`term a` RAND `term b`", "", "#GIVETH A DEONTIC Party Act", "#`term a` MEANS", "#  EXPIRES ON 90", "#    PARTY Seller SHANT leak", "", "#GIVETH A DEONTIC Party Act", "#`term b` MEANS", "#  EXPIRES ON 50", "#    PARTY Seller SHANT leak"]
      kinds terms `shouldReturn` [named, named]
      -- the ban that the second term writes after its ending does stand beside the first, whose ban is then not named
      kinds (init (init terms) <> ["#  EXPIRES ON 50", "#    PARTY Seller SHANT deliver", "#  HENCE PARTY Seller SHANT leak"]) `shouldReturn` [named]
    it "prints the ban as it was written, with its condition and its time, and not what follows it" $ do
      ns <- noticesOf ["EXPIRES ON 90", "  PARTY Seller SHANT act PROVIDED `is a leak` act WITHIN 95 HENCE deposit"]
      [ n.ban | n@BanEndsWithTerm {} <- ns ] `shouldBe` ["PARTY Seller MUST NOT act PROVIDED (`is a leak` OF act) WITHIN 95"]
    it "names a ban that another one stands beside, when the party or the act is not the same" $ do
      kinds ["EXPIRES ON 90", "  PARTY Seller SHANT leak", "HENCE PARTY Buyer SHANT leak WITHIN 1000"] `shouldReturn` [named]
      kinds ["EXPIRES ON 90", "  PARTY Seller SHANT leak", "HENCE PARTY Seller SHANT deliver WITHIN 1000"] `shouldReturn` [named]
      kinds ["(EXPIRES ON 90", "   PARTY Seller SHANT leak)", "RAND PARTY Seller MUST deliver WITHIN 30"] `shouldReturn` [named]
    it "says nothing of a ban whose own time is over by the last day, and names one whose time is not" $ do
      kinds ["EXPIRES ON 90", "  PARTY Seller SHANT leak WITHIN 5"] `shouldReturn` []
      kinds ["EXPIRES ON 90", "  PARTY Seller SHANT leak WITHIN 90"] `shouldReturn` []
      kinds ["EXPIRES ON 90", "  PARTY Seller SHANT leak WITHIN 91"] `shouldReturn` [named]
      kinds ["UNTIL PARTY Buyer DOES terminate", "  PARTY Seller SHANT leak WITHIN 5"] `shouldReturn` [named]
    it "says nothing of a permission, or of a duty" $ do
      kinds ["EXPIRES ON 90", "  PARTY Seller MAY leak"] `shouldReturn` []
      kinds ["EXPIRES ON 90", "  PARTY Seller MUST deliver WITHIN 5"] `shouldReturn` []
    it "says nothing of a ban that nothing ends" $
      kinds ["PARTY Seller SHANT leak"] `shouldReturn` []
    it "names a ban in a rule that ends in a WHERE or holds a LET, and not one that stands again after the term" $ do
      let whereBan = ["", "#GIVETH A DEONTIC Party Act", "#`banned where` MEANS PARTY who SHANT leak", "#  WHERE who MEANS Seller"]
          letBan = ["", "#GIVETH A DEONTIC Party Act", "#`banned let` MEANS", "#  LET who MEANS Seller IN PARTY who SHANT leak"]
      kinds (["EXPIRES ON 90", "  (`banned where`)"] <> whereBan) `shouldReturn` [named]
      kinds (["EXPIRES ON 90", "  (`banned let`)"] <> letBan) `shouldReturn` [named]
      kinds (["EXPIRES ON 90", "  (`banned where`) RAND (PARTY Buyer MUST pay WITHIN 5)"] <> whereBan) `shouldReturn` [named]
      kinds (["EXPIRES ON 90", "  (`banned where`)", "HENCE (`banned where`)"] <> whereBan) `shouldReturn` []
      kinds (["EXPIRES ON 90", "  (`banned let`)", "HENCE (`banned let`)"] <> letBan) `shouldReturn` []
    it "reads rules that share a rule many times over in time that does not grow with the ways through them" $ do
      ns <- within 5 (noticesOf (["EXPIRES ON 10", "  (n0)"] <> sharedChain 2 40 "PARTY Seller SHANT leak"))
      length [ () | BanEndsWithTerm {} <- ns ] `shouldBe` 1
      ns3 <- within 5 (noticesOf (["EXPIRES ON 10", "  (n0)"] <> sharedChain 3 25 "PARTY Seller SHANT leak"))
      length [ () | BanEndsWithTerm {} <- ns3 ] `shouldBe` 1
    it "leaves what the file runs to as it was" $ do
      (result, notes) <- answers ["EXPIRES ON 10", "  PARTY Seller SHANT leak"] ["PARTY Seller DOES leak AT 3"]
      result `shouldSatisfy` ("DEONTIC BREACHED" `T.isPrefixOf`)
      notes `shouldBe` []

  describe "whose a line is" $ do
    it "an UNTIL in line with the heading ends the part, and not a ban above it" $
      fst <$> answers ["UNTIL PARTY Buyer DOES terminate", "  HENCE PARTY Seller SHANT leak", "UNTIL PARTY Seller DOES terminate", "    PARTY Seller MUST deliver WITHIN 10"] ["PARTY Seller DOES terminate AT 2", "(WAITUNTIL 30)"]
        `shouldReturn` "FULFILLED"
    refuses "an UNTIL in line with the clauses of the rule round a ban" ["PARTY Seller SHANT leak WITHIN 5", "  HENCE PARTY Seller SHANT deliver", "  UNTIL PARTY Buyer DOES terminate"] (2, 2) "parse/ending-misplaced" "does not go here"
    refuses "an UNTIL on the last of several rules" ["(PARTY Seller MUST deliver WITHIN 5) RAND PARTY Seller SHANT leak UNTIL PARTY Buyer DOES terminate"] (0, 66) "parse/ending-hence-unclear" "all that is joined with it"
    it "a ban in brackets may have one there" $
      clean ["(PARTY Seller MUST deliver WITHIN 5) RAND (PARTY Seller SHANT leak UNTIL PARTY Buyer DOES terminate)"]
    refuses "a RAND in line with the heading" ["UNTIL PARTY Buyer DOES terminate", "  sale", "RAND deposit"] (2, 0) "parse/ending-hence-unclear" "stands beside it"
    refuses "a WITHIN in line with the heading" ["UNTIL PARTY Buyer DOES terminate", "  PARTY Seller MUST deliver", "WITHIN 10"] (2, 0) "parse/ending-hence-unclear" "stands left of the part"
    refuses "a HENCE after a part that is a name" ["UNTIL PARTY Buyer DOES terminate", "  sale", "  HENCE deposit"] (2, 2) "parse/ending-hence-unclear" "the part ends in a name"
    refuses "an OR before the first act" ["UNTIL OR PARTY Buyer DOES terminate", "  sale"] (0, 6) "parse/unexpected-OR" "unexpected OR"

  describe "what becomes of it" $ do
    it "is what a second program says, for the contracts in golden/endings-cases.l4, in one call and in two" $ do
      src <- readCases
      results <- ran src
      let wanted = expectations (T.lines src)
      length results `shouldBe` length wanted
      length wanted `shouldSatisfy` (> 480)
      [ (n, want, text) | (n, want, text) <- zip3 [1 :: Int ..] wanted (map fst results), not (agrees want text) ] `shouldBe` []
    it "is over when the act comes, and what follows starts then" $
      answers ["UNTIL PARTY Buyer DOES terminate", "  sale", "HENCE deposit"] ["PARTY Buyer DOES terminate AT 4"]
        `shouldReturn` ("PARTY Seller MUST pay WITHIN 30 HENCE FULFILLED", ["The part under UNTIL ended at 4. Ended unfinished: PARTY Seller MUST deliver, due by 10."])
    it "runs only what follows the ending that came" $ do
      fst <$> answers several ["PARTY Seller DOES terminate AT 4"] `shouldReturn` "FULFILLED"
      fst <$> answers several ["PARTY Seller DOES pay AT 5", "(WAITUNTIL 91)"] `shouldReturn` "PARTY Buyer MUST pay WITHIN 29 HENCE FULFILLED"
    it "keeps what an earlier failure left owing, and says so" $
      answers ["UNTIL PARTY Buyer DOES terminate", "  PARTY Seller MUST deliver WITHIN 10 LEST deposit"] ["PARTY Buyer DOES terminate AT 12"]
        `shouldReturn` ("PARTY Seller MUST pay WITHIN 28 HENCE FULFILLED", ["The part under UNTIL ended at 12. Kept, for an earlier failure: PARTY Seller MUST pay, due by 40."])
    it "has done nothing if all was done before the act, and says so" $
      answers ["UNTIL PARTY Buyer DOES terminate", "  PARTY Seller MUST deliver WITHIN 10", "HENCE deposit"] ["PARTY Seller DOES deliver AT 2", "PARTY Buyer DOES terminate AT 12"]
        `shouldReturn` ("FULFILLED", ["All that an UNTIL or EXPIRES could end was done before the ending came, so it is over, and what would have followed the ending does not start."])
    it "drops what a remedy done after the end would lead back to, and says so" $
      answers ["UNTIL PARTY Buyer DOES terminate", "  PARTY Seller MUST deliver WITHIN 10 LEST PARTY Seller MUST pay WITHIN 5 HENCE sale"] ["PARTY Buyer DOES terminate AT 12", "PARTY Seller DOES pay AT 14"]
        `shouldReturn` ("FULFILLED",
          [ "The part under UNTIL ended at 12. Kept, for an earlier failure: PARTY Seller MUST pay, due by 15."
          , "What would come next at 14 does not start, because the part it is in ended at 12: sale" ])
    it "does not take an act of ANY PARTY that ends a remedy for the party in breach doing what it asks" $ do
      let remedy who = ["UNTIL PARTY Buyer DOES terminate", "  PARTY Seller MUST deliver WITHIN 10 LEST", "    (UNTIL " <> who <> " DOES pay", "       PARTY Seller MUST collect WITHIN 30", "     HENCE PARTY Seller MUST deliver WITHIN 5)"]
          acts = ["PARTY Buyer DOES terminate AT 12", "PARTY Seller DOES pay AT 14"]
      fst <$> answers (remedy "ANY PARTY") acts `shouldReturn` "PARTY Seller MUST deliver WITHIN 5 HENCE FULFILLED"
      fst <$> answers (remedy "PARTY Seller") acts `shouldReturn` "FULFILLED"
    it "names the day in a notice, and not the name it has in the rule" $
      snd <$> answers (bracketed notice <> ["RAND PARTY Buyer SHANT leak WITHIN 90"]) ["PARTY Buyer DOES `give notice` 60 AT 10", "PARTY Buyer DOES `withdraw` 60 AT 20"]
        `shouldReturn` ["The withdrawal at 20 came after the time for it was over, so it does nothing."]
    it "says that a withdrawal came too late" $ do
      (text, notes) <- answers notice ["PARTY Buyer DOES `give notice` 60 AT 10", "PARTY Buyer DOES `withdraw` 60 AT 20"]
      notes `shouldBe` ["The withdrawal at 20 came after the time for it was over, so it does nothing."]
      text `shouldSatisfy` ("EXPIRES AFTER 40" `T.isInfixOf`)
    it "is as if no notice had been given when it is withdrawn in time" $ do
      (text, notes) <- answers notice ["PARTY Buyer DOES `give notice` 60 AT 10", "PARTY Buyer DOES `withdraw` 60 AT 14", "(WAITUNTIL 61)"]
      notes `shouldBe` []
      text `shouldNotSatisfy` ("EXPIRES AFTER" `T.isInfixOf`)
    it "ends nothing by a notice of a day that is over, or one that fails its condition, and says so" $ do
      snd <$> answers notice ["PARTY Buyer DOES `give notice` 3 AT 10"]
        `shouldReturn` ["A notice given at 10 names 3 as the last day, which is over: it ends nothing."]
      snd <$> answers ["EXPIRES ON end", "  WHEN PARTY Buyer DOES `give notice` end PROVIDED end AT LEAST 40", "    undated"] ["PARTY Buyer DOES `give notice` 30 AT 10"]
        `shouldReturn` ["The notice at 10 did not meet its condition, so it ends nothing."]
    it "starts nothing when the last day was over before the part began, not even a record" $
      answers
        [ "PARTY Buyer MUST pay WITHIN 20 HENCE late", "", "#GIVETH A DEONTIC Party Act", "#late MEANS"
        , "EXPIRES ON 5", "  RECORD `begun` IS 1 HENCE undated", "HENCE deposit" ]
        ["PARTY Buyer DOES pay AT 8"]
        `shouldReturn` ("FULFILLED", ["The last day, 5, was over before this part began at 8: nothing in it is owed."])
    it "prints, while it runs, as its ending lines over what is left of the part" $ do
      fst <$> answers ["UNTIL PARTY Buyer DOES terminate WITHIN 30", "  sale", "HENCE deposit"] ["PARTY Seller DOES deliver AT 4"]
        `shouldReturn` T.intercalate "\n"
          [ "UNTIL PARTY Buyer DOES terminate WITHIN 26"
          , "  PARTY Buyer MUST pay WITHIN 30 HENCE FULFILLED"
          , "HENCE deposit" ]
      fst <$> answers (bracketed notice <> ["RAND PARTY Seller SHANT leak WITHIN 90"]) ["PARTY Buyer DOES `give notice` 60 AT 10", "(WAITUNTIL 12)"]
        `shouldReturn` T.intercalate "\n"
          [ "(EXPIRES AFTER 48"
          , "   UNLESS PARTY Buyer DOES withdraw end WITHIN 3"
          , " EXPIRES ON end"
          , "   WHEN PARTY Buyer DOES `give notice` end"
          , "   UNLESS PARTY Buyer DOES withdraw end WITHIN 5"
          , "     PARTY Seller MUST deliver HENCE FULFILLED LEST (BREACH BY Seller)) RAND PARTY Seller MUST NOT leak WITHIN 78 HENCE FULFILLED" ]

    it "ends a group whose own time is up only after the last day" $
      answers ["EXPIRES ON 10", "  EVERY p IN (LIST Buyer, Seller) MUST deliver", "    ONCE ALL HAVE WITHIN 20 HENCE FULFILLED"] ["(WAITUNTIL 21)"]
        `shouldReturn` ("FULFILLED", ["The last day, 10, is over. Ended unfinished: PARTY Buyer MUST deliver, due by 20; PARTY Seller MUST deliver, due by 20."])
    it "keeps a group that a failure led to, with its own time, however late the next event is" $
      for_ [["(WAITUNTIL 15)"], ["(WAITUNTIL 8)", "(WAITUNTIL 15)"]] \ events -> do
        (text, notes) <- answers
          [ "EXPIRES ON 7", "  PARTY Buyer MUST pay WITHIN 1 LEST (EVERY p IN (LIST Buyer, Seller) MUST deliver WITHIN 30 ONCE ALL HAVE WITHIN 10 HENCE FULFILLED)" ] events
        (T.isPrefixOf "DEONTIC BREACHED" text, "11" `elem` T.words text) `shouldBe` (True, True)
        notes `shouldBe` ["The last day, 7, is over. Kept, for an earlier failure: PARTY Buyer MUST deliver, due by 11; PARTY Seller MUST deliver, due by 11."]
    it "leaves a breach by one of a group standing, whoever still waits in it" $ do
      let brokenAt3 body events = do
            (text, _) <- answers body events
            T.words text `shouldSatisfy` (["DEONTIC", "BREACHED:"] `isPrefixOf`)
            text `shouldSatisfy` (\ t -> "3" `elem` T.words t)
          both = ["  EVERY p IN (LIST Buyer, Seller) MUST deliver WITHIN (IF p EQUALS Buyer THEN 3 ELSE 9)", "    ONCE ALL HAVE HENCE FULFILLED"]
      brokenAt3 ("UNTIL PARTY Buyer DOES terminate" : both) ["PARTY Buyer DOES terminate AT 5"]
      brokenAt3 ("EXPIRES ON 5" : both) ["(WAITUNTIL 6)"]
      brokenAt3 ["UNTIL PARTY Buyer DOES terminate", "  EVERY p IN (LIST Buyer, Seller) SHANT leak ONCE ALL HAVE HENCE FULFILLED"] ["PARTY Seller DOES leak AT 3", "PARTY Buyer DOES terminate AT 5"]
    it "keeps a remedy whose window has still to open with that window" $ do
      let body = ["EXPIRES ON 10", "  PARTY Seller MUST deliver WITHIN 5 LEST PARTY Seller MUST pay AFTER 10 WITHIN 5"]
      answers body ["(WAITUNTIL 11)"]
        `shouldReturn` ("PARTY Seller MUST pay AFTER 4 WITHIN 5 HENCE FULFILLED", ["The last day, 10, is over. Kept, for an earlier failure: PARTY Seller MUST pay, due by 20."])
      for_ [["PARTY Seller DOES pay AT 14"], ["(WAITUNTIL 11)", "PARTY Seller DOES pay AT 14"]] \ early -> do
        (text, _) <- answers body (early <> ["(WAITUNTIL 60)"])
        text `shouldSatisfy` ("DEONTIC BREACHED" `T.isPrefixOf`)
      fst <$> answers body ["PARTY Seller DOES pay AT 16"] `shouldReturn` "FULFILLED"
    it "lists what ended with the day it was due, also while its window had still to open" $
      answers ["UNTIL PARTY Buyer DOES terminate", "  PARTY Seller MUST pay AFTER 10 WITHIN 5"] ["PARTY Buyer DOES terminate AT 3"]
        `shouldReturn` ("FULFILLED", ["The part under UNTIL ended at 3. Ended unfinished: PARTY Seller MUST pay, due by 15."])
    it "treats a length of time below nothing as a last day that is over" $
      answers ["EXPIRES AFTER (2 MINUS 5)", "  sale", "HENCE deposit"] ["(WAITUNTIL 1)"]
        `shouldReturn` ("FULFILLED", ["The last day, -3, was over before this part began at 0: nothing in it is owed."])
    it "counts what follows a last day from that day, also as OF THE JOIN" $
      fst <$> answers ["EXPIRES ON 20", "  PARTY Seller SHANT leak", "HENCE PARTY Buyer MUST pay WITHIN 5 OF THE JOIN"] ["(WAITUNTIL 21)"]
        `shouldReturn` "PARTY Buyer MUST pay WITHIN 4 HENCE FULFILLED"
    it "makes a record that follows an act in the record of whoever did it, also under ANY PARTY" $
      for_ ["PARTY Buyer", "ANY PARTY"] \ who ->
        fst <$> answers
          [ "UNTIL " <> who <> " DOES terminate", "  sale"
          , "HENCE RECORD `ended it` IS TRUE HENCE PARTY Seller MUST pay PROVIDED (RECALL Buyer's `ended it`) EQUALS JUST TRUE WITHIN 5" ]
          ["PARTY Buyer DOES terminate AT 3", "PARTY Seller DOES pay AT 4"]
          `shouldReturn` "FULFILLED"
    it "tells whether the party in breach has done what was asked by what the party is, and not by how it is written" $ do
      results <- ran $ T.unlines
        [ "DECLARE Person HAS name IS A STRING, size IS A NUMBER"
        , "DECLARE Act IS ONE OF go, pay, fix, stop"
        , "GIVEN n IS A NUMBER"
        , "GIVETH A Person"
        , "Ann n MEANS Person WITH name IS \"Ann\", size IS n MINUS n"
        , "GIVEN n IS A NUMBER"
        , "GIVETH A Person"
        , "Cat n MEANS Person WITH name IS \"Cat\", size IS n MINUS n"
        , "bob MEANS Person WITH name IS \"Bob\", size IS 1"
        , "GIVETH A DEONTIC Person Act"
        , "c MEANS"
        , "  UNTIL PARTY bob DOES stop"
        , "    PARTY (Ann 2) MUST go WITHIN 10 LEST PARTY (Ann 3) MUST fix WITHIN 20 HENCE PARTY bob MUST pay WITHIN 7"
        , "#TRACE c AT 0 WITH"
        , "  PARTY bob DOES stop AT 11"
        , "  PARTY (Ann 4) DOES fix AT 12"
        , "  (WAITUNTIL 60)"
        , "GIVETH A DEONTIC Person Act"
        , "another MEANS"
        , "  UNTIL PARTY bob DOES stop"
        , "    PARTY (Ann 2) MUST go WITHIN 10 LEST PARTY (Cat 3) SHANT fix WITHIN 5 HENCE PARTY bob MUST pay WITHIN 7"
        , "#TRACE another AT 0 WITH"
        , "  PARTY bob DOES stop AT 11"
        , "  (WAITUNTIL 60)"
        , "GIVETH A DEONTIC Person Act"
        , "`not needed` MEANS"
        , "  UNTIL PARTY bob DOES stop"
        , "    PARTY (Ann (1 DIVIDED BY 0)) MUST go WITHIN 10 LEST PARTY bob MUST fix WITHIN 20 HENCE PARTY bob MUST pay WITHIN 7"
        , "#TRACE `not needed` AT 0 WITH"
        , "  PARTY bob DOES fix AT 12"
        , "  PARTY bob DOES pay AT 13" ]
      case map (T.words . fst) results of
        [cured, another, notNeeded] -> do
          cured `shouldBe` ["FULFILLED"]
          -- Cat keeps the ban, and did not fail: what follows is still owed
          (take 2 another, "22" `elem` another) `shouldBe` (["DEONTIC", "BREACHED:"], True)
          notNeeded `shouldBe` ["FULFILLED"]
        _ -> expectationFailure "not three answers"
    it "ends both sides of an ROR alike, also when one runs after the other" $ do
      let contract = \ end side ->
            [ "GIVETH A DEONTIC Party Act", "a MEANS", "  " <> end, "    " <> side "5"
            , "GIVETH A DEONTIC Party Act", "b MEANS", "  " <> end, "    " <> side "unsupplied" ]
          part due x = "(PARTY P MUST go" <> due <> " HENCE PARTY P MAY pay WITHIN " <> x <> ") ROR (PARTY R MUST pay" <> due <> " LEST PARTY R MUST fix WITHIN 5)"
          remedy due x = "PARTY P MUST go" <> due <> " LEST ((PARTY Q MUST pay WITHIN 5 HENCE PARTY Q MAY stop WITHIN " <> x <> ") ROR (PARTY R MUST fix WITHIN 14))"
          runs body end due traces = ran $ T.unlines $
            [ "DECLARE Party IS ONE OF P, Q, R", "DECLARE Act IS ONE OF go, pay, fix, stop", "ASSUME unsupplied IS A NUMBER" ]
            <> contract end (body due)
            <> concat [ ("#TRACE " <> name <> " AT 0 WITH") : map ("  " <>) happens | happens <- traces, name <- ["a", "b"] ]
          alike body end due traces = do
            results <- runs body end due traces
            length results `shouldBe` 2 * length traces
            for_ (zip (everyOther results) (everyOther (drop 1 results))) (uncurry shouldBe)
          everyOther = \ case { x : rest -> x : everyOther (drop 1 rest); [] -> [] }
      for_ [" WITHIN 7", " WITHIN 9", " WITHIN 5", ""] \ due -> do
        alike part "EXPIRES ON 7" due [["(WAITUNTIL 60)"], ["(WAITUNTIL 8)", "PARTY R DOES fix AT 9"], ["(WAITUNTIL 7)", "(WAITUNTIL 60)"]]
        alike part "UNTIL PARTY Q DOES stop" due [["PARTY Q DOES stop AT 7", "(WAITUNTIL 60)"], ["PARTY Q DOES stop AT 5", "PARTY R DOES fix AT 9"]]
      -- one that begins with a missed deadline, and the act that shows it missed ends the part
      alike remedy "UNTIL PARTY R DOES fix" " WITHIN 10" [["PARTY R DOES fix AT 12", "(WAITUNTIL 90)"], ["(WAITUNTIL 11)", "PARTY R DOES fix AT 12", "(WAITUNTIL 90)"]]
      alike remedy "EXPIRES ON 12" " WITHIN 10" [["(WAITUNTIL 90)"], ["(WAITUNTIL 13)", "PARTY R DOES fix AT 20"], ["(WAITUNTIL 11)", "(WAITUNTIL 90)"]]
    it "is over when the second side of an ROR was done before the act, also when that side runs second" $ do
      let later = ["  EXPIRES ON 20 HENCE (PARTY Q MUST pay WITHIN 5)"]
      results <- ran $ T.unlines $
        [ "DECLARE Party IS ONE OF P, Q, R", "DECLARE Act IS ONE OF go, pay, fix, stop", "ASSUME unsupplied IS A NUMBER" ]
        <> concat
          [ [ "GIVETH A DEONTIC Party Act", name <> " MEANS", "  UNTIL PARTY Q DOES stop HENCE (PARTY Q MUST fix WITHIN 5)" ] <> day
            <> [ "    (PARTY P MUST go WITHIN 20 HENCE PARTY P MAY pay WITHIN " <> x <> ") ROR (PARTY R MAY pay WITHIN 4)" ]
          | (name, day, x) <- [("a", [], "5"), ("b", [], "unsupplied"), ("c", later, "5"), ("d", later, "unsupplied")] ]
        <> concat [ ["#TRACE " <> name <> " AT 0 WITH", "  PARTY Q DOES stop AT 6"] | name <- ["a", "b", "c", "d"] ]
      let overBefore = ("FULFILLED", ["All that an UNTIL or EXPIRES could end was done before the ending came, so it is over, and what would have followed the ending does not start."])
      -- a last day that something follows is still to come, so there the act ends it
      results `shouldBe` [overBefore, overBefore, ("PARTY Q MUST fix WITHIN 5 HENCE FULFILLED", []), ("PARTY Q MUST fix WITHIN 5 HENCE FULFILLED", [])]
    it "waits for the length of time if nobody supplied it, and needs no start to count a number" $ do
      let said lines' = do
            r <- checkedText (T.unlines (["DECLARE Party IS ONE OF P, Q", "DECLARE Act IS ONE OF go, pay", "ASSUME len IS A NUMBER", "ASSUME begins IS A NUMBER", "GIVETH A DEONTIC Party Act", "c MEANS"] <> lines'))
            cfg <- resolveEvalConfig (Just (UTCTime (fromGregorian 2026 1 31) 0)) apiDefaultPolicy
            (_, results) <- execEvalModuleWithEnv cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
            pure (T.concat (map (T.unwords . T.words . prettyEvalDirectiveResult) results))
      waits <- said ["  EXPIRES AFTER len", "    PARTY P MUST go WITHIN 10", "#TRACE c AT 0 WITH", "  PARTY P DOES go AT 3"]
      waits `shouldSatisfy` ("I needed to know the value of len" `T.isInfixOf`)
      counts <- said ["  EXPIRES AFTER 30", "    PARTY P MUST go WITHIN 10", "#TRACE c AT begins WITH"]
      counts `shouldSatisfy` ("EXPIRES AFTER 30 PARTY P MUST go WITHIN 10" `T.isInfixOf`)
    it "can be for cause: an ending line reads what became of a duty in the part" $ do
      let byCause word part events = map fst <$> ran (T.unlines (
            [ "DECLARE Party IS ONE OF Customer, Provider", "DECLARE Act IS ONE OF deliver, pay, terminate, inspect"
            , "GIVETH A DEONTIC Party Act", "c MEANS"
            , "  UNTIL PARTY Customer DOES terminate PROVIDED " <> word <> " (PARTY Provider MUST deliver)"
            , "    " <> part, "  HENCE PARTY Provider MUST inspect WITHIN 100", "#TRACE c AT 0 WITH" ] <> map ("  " <>) events))
          paid = "PARTY Provider MUST deliver WITHIN 10 LEST PARTY Provider MUST pay WITHIN 5 HENCE PARTY Customer MUST inspect WITHIN 100"
          beside = "(PARTY Provider MUST deliver WITHIN 10 LEST PARTY Provider MUST pay WITHIN 5) RAND PARTY Customer MUST pay WITHIN 50"
          terminates day = "PARTY Customer DOES terminate AT " <> day
          ends = \ case { [t] -> not ("UNTIL" `T.isPrefixOf` t) && "PARTY Provider MUST inspect" `T.isInfixOf` t; _ -> False }
          runsOn = \ case { [t] -> "UNTIL PARTY Customer DOES terminate" `T.isPrefixOf` t; _ -> False }
      for_
        [ ("EVER FAILED", paid, [terminates "12"], True)
        , ("EVER FAILED", paid, ["(WAITUNTIL 11)", terminates "12"], True)
          -- on the last day itself nothing has failed
        , ("EVER FAILED", paid, [terminates "10"], False)
        , ("EVER FAILED", paid, [terminates "4"], False)
        , ("EVER FAILED", paid, ["PARTY Provider DOES pay AT 12", terminates "13"], True)
          -- what a repair leads to is part of it
        , ("UNCURED", paid, ["PARTY Provider DOES pay AT 12", terminates "13"], True)
        , ("UNCURED", paid, [terminates "12"], True)
        , ("EVER FAILED", beside, [terminates "12"], True)
        , ("EVER FAILED", beside, ["PARTY Provider DOES deliver AT 3", terminates "12"], False)
        , ("UNCURED", beside, ["PARTY Provider DOES pay AT 12", terminates "13"], False)
        , ("OUTSTANDING", paid, [terminates "4"], True)
        , ("OUTSTANDING", paid, [terminates "12"], False)
        ] \ (word, part, events, wanted) -> do
          text <- byCause word part events
          (word, events, if wanted then ends text else runsOn text) `shouldBe` (word, events, True)
      -- an act that came too early ends nothing, and the contract goes on
      byCause "EVER FAILED" paid [terminates "10", "PARTY Provider DOES pay AT 11", "PARTY Customer DOES inspect AT 12"] `shouldReturn` ["FULFILLED"]
      late <- byCause "EVER FAILED" paid [terminates "10", "(WAITUNTIL 11)", terminates "12"]
      late `shouldSatisfy` ends
    it "for cause leaves a breach that came before it as it was" $
      for_
        [ ("EVER FAILED (PARTY P MUST go)", "(PARTY P MUST go WITHIN 30) RAND (PARTY Q MUST pay WITHIN 60)", ["PARTY Q DOES stop AT 40"])
        , ("EVER FAILED (PARTY P MUST go)", "(PARTY P MUST go WITHIN 30) RAND (PARTY Q MUST pay WITHIN 60)", ["(WAITUNTIL 31)", "PARTY Q DOES stop AT 40"])
        , ("OUTSTANDING (PARTY Q MUST pay)", "(PARTY Q MUST pay WITHIN 60) RAND (PARTY P MUST go WITHIN 30)", ["PARTY Q DOES stop AT 40"])
        , ("EVER FAILED (PARTY P MUST go)", "((PARTY P MUST go WITHIN 20) ROR (PARTY P MUST pay WITHIN 30)) RAND (PARTY Q MUST pay WITHIN 60)", ["PARTY Q DOES stop AT 40"])
        , ("EVER FAILED (PARTY P MUST go)", "((PARTY P MUST go WITHIN 30) RAND (PARTY Q MUST pay WITHIN 60)) RAND (PARTY Q MUST pay WITHIN 70)", ["PARTY Q DOES stop AT 40"])
        ] \ (asked, part, events) -> do
          results <- ran $ T.unlines $
            [ "DECLARE Party IS ONE OF P, Q", "DECLARE Act IS ONE OF go, pay, stop", "GIVETH A DEONTIC Party Act", "c MEANS"
            , "  UNTIL PARTY Q DOES stop PROVIDED " <> asked, "    " <> part, "#TRACE c AT 0 WITH" ] <> map ("  " <>) events
          (part, events, [ (T.isPrefixOf "DEONTIC BREACHED" t, "30" `T.isInfixOf` t) | (t, _) <- results ]) `shouldBe` (part, events, [(True, True)])
    it "is answered for cause after a breach, with every word, whatever follows and whatever is round it" $
      for_ [ (word, part, whole) | word <- ["EVER FAILED", "UNCURED", "NOT REPAIRED", "NOT OUTSTANDING"]
           , part <- ["PARTY P MUST go WITHIN 30", "(PARTY P MUST go WITHIN 30) RAND (PARTY Q MUST pay WITHIN 60)"]
           , whole <- [["  ended"], ["  EXPIRES ON 90", "    ended"], ["  ended RAND (PARTY P MUST see WITHIN 80)"], ["  (PARTY P MUST see WITHIN 80) RAND ended"]] ] \ (word, part, whole) -> do
        results <- ran $ T.unlines $
          [ "DECLARE Party IS ONE OF P, Q", "DECLARE Act IS ONE OF go, pay, stop, refund, see", "GIVETH A DEONTIC Party Act", "ended MEANS"
          , "  UNTIL PARTY Q DOES stop PROVIDED " <> word <> " (PARTY P MUST go)", "    " <> part, "  HENCE PARTY P MUST refund WITHIN 5 LEST BREACH BY P BECAUSE \"no refund\""
          , "GIVETH A DEONTIC Party Act", "c MEANS" ] <> whole <> ["#TRACE c AT 0 WITH", "  PARTY Q DOES stop AT 40", "  WAITUNTIL 46"]
        (word, part, whole, [ (T.isPrefixOf "DEONTIC BREACHED" t, "30" `T.isInfixOf` t, "no refund" `T.isInfixOf` t) | (t, _) <- results ]) `shouldBe` (word, part, whole, [(True, True, True)])
    it "says that a duty of the part is outstanding, also when what stands round the UNTIL is breached" $
      for_ [("OUTSTANDING", True), ("EVER FAILED", False)] \ (word, ends) -> do
        results <- ran $ T.unlines
          [ "DECLARE Party IS ONE OF P, Q", "DECLARE Act IS ONE OF go, see, stop, refund", "GIVETH A DEONTIC Party Act", "ended MEANS"
          , "  UNTIL PARTY Q DOES stop PROVIDED " <> word <> " (PARTY P MUST go)", "    PARTY P MUST go WITHIN 30", "  HENCE PARTY P MUST refund WITHIN 5 LEST BREACH BY P BECAUSE \"no refund\""
          , "GIVETH A DEONTIC Party Act", "c MEANS (PARTY P MUST see WITHIN 20) RAND ended", "#TRACE c AT 0 WITH", "  PARTY Q DOES stop AT 25", "  WAITUNTIL 31" ]
        (word, [ (T.isPrefixOf "DEONTIC BREACHED" t, "no refund" `T.isInfixOf` t) | (t, _) <- results ]) `shouldBe` (word, [(True, ends)])
    it "is a power and no permission: no read of the norm log sees an ending line" $
      for_ [("EXERCISED", ["PARTY Q DOES stop AT 5"]), ("OUTSTANDING", ["(WAITUNTIL 5)"])] \ (word, earlier) -> do
        results <- ran $ T.unlines $
          [ "DECLARE Party IS ONE OF P, Q, R", "DECLARE Act IS ONE OF go, stop, ask"
          , "GIVETH A DEONTIC Party Act", "part MEANS", "  UNTIL PARTY Q DOES stop", "    (PARTY P MUST go WITHIN 50) RAND (PARTY Q MAY stop WITHIN 2)"
          , "GIVETH A DEONTIC Party Act", "c MEANS part RAND (PARTY R MUST ask PROVIDED " <> word <> " (PARTY Q MAY stop) WITHIN 3)", "#TRACE c AT 0 WITH" ]
          <> map ("  " <>) (["(WAITUNTIL 3)"] <> earlier <> ["PARTY R DOES ask AT 6", "(WAITUNTIL 7)"])
        map (T.isPrefixOf "DEONTIC BREACHED" . fst) results `shouldBe` [True]
    it "lets two ending lines ask about one duty, also on the day the contract starts" $ do
      let contract day =
            [ "DECLARE Party IS ONE OF P, Q", "DECLARE Act IS ONE OF go, pay, stop", "GIVETH A DEONTIC Party Act", "c MEANS"
            , "  UNTIL PARTY Q DOES stop PROVIDED EVER FAILED (PARTY P MUST go) HENCE (PARTY P MUST pay WITHIN 5)"
            , "  UNTIL PARTY Q DOES stop PROVIDED OUTSTANDING (PARTY P MUST go) HENCE (PARTY Q MUST pay WITHIN 5)"
            , "    PARTY P MUST go WITHIN 10 LEST PARTY P MUST go WITHIN 5", "#TRACE c AT 0 WITH", "  PARTY Q DOES stop AT " <> day ]
      for_ ["0", "1"] \ day -> do
        results <- ran (T.unlines (contract day))
        map fst results `shouldBe` ["PARTY Q MUST pay WITHIN 5 HENCE FULFILLED"]
    it "does not answer a read in an ending line while a side of the part has not been run" $ do
      r <- checkedText $ T.unlines
        [ "DECLARE Party IS ONE OF P, Q, R", "DECLARE Act IS ONE OF go, pay, stop", "ASSUME unsupplied IS A NUMBER", "GIVETH A DEONTIC Party Act", "c MEANS"
        , "  UNTIL PARTY Q DOES stop PROVIDED OUTSTANDING (PARTY R MUST pay)"
        , "    (PARTY P MUST go WITHIN 20 HENCE PARTY P MAY pay WITHIN unsupplied) ROR (PARTY R MUST pay WITHIN 30)", "#TRACE c AT 0 WITH", "  PARTY Q DOES stop AT 6" ]
      cfg <- resolveEvalConfig (Just (UTCTime (fromGregorian 2026 1 31) 0)) apiDefaultPolicy
      (_, results) <- execEvalModuleWithEnv cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
      T.unwords (map prettyEvalDirectiveResult results) `shouldSatisfy` ("the record does not have the second side yet. Supply the input." `T.isInfixOf`)
    it "says that it could not tell, when a notice may have come after all was done" $ do
      let contract x =
            [ "DECLARE Party IS ONE OF P, Q, R", "DECLARE Act IS ONE OF go, pay, fix, stop", "ASSUME unsupplied IS A NUMBER"
            , "GIVETH A DEONTIC Party Act", "c MEANS", "  EXPIRES ON (THE JOIN PLUS 4)", "    WHEN PARTY Q DOES stop"
            , "    (PARTY P MUST go WITHIN 20 HENCE PARTY P MAY pay WITHIN " <> x <> ") ROR (PARTY R MAY pay WITHIN 2)"
            , "  HENCE PARTY Q MUST fix WITHIN 5", "#TRACE c AT 0 WITH", "  PARTY Q DOES stop AT 3" ]
      ran (T.unlines (contract "5")) >>= (`shouldBe` ["FULFILLED"]) . map fst
      late <- ran (T.unlines (contract "unsupplied"))
      map (filter ("The notice at 3 is taken to count, and that may be wrong" `T.isPrefixOf`) . snd) late `shouldSatisfy` all ((== 1) . length)
    it "does not take a number of seconds for a day, as the service's clock would give it" $ do
      let stops at' body wanted = do
            r <- checkedText (source (body <> ["", "#TRACE c AT " <> at' <> " WITH"]))
            cfg <- resolveEvalConfig (Just (UTCTime (fromGregorian 2026 1 31) 0)) apiDefaultPolicy
            (_, results) <- execEvalModuleWithEnv cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
            T.concat (map (T.unwords . T.words . prettyEvalDirectiveResult) results) `shouldSatisfy` (wanted `T.isInfixOf`)
      stops "1766700000" ["EXPIRES ON (DATE_FROM_DMY 31 12 2026)", "  sale"] "L4 does not say yet which day a second is on for a contract"

    it "leaves no duty open behind it, however often the part begins again" $ do
      let rounds = T.unlines (map ("  " <>) [ "PARTY Buyer DOES terminate AT " <> T.pack (show n) | n <- [1 .. 200 :: Int] ])
      r <- checkedText (source ["UNTIL PARTY Buyer DOES terminate", "  sale", "HENCE c", "", "#TRACE c AT 0 WITH"] <> rounds)
      cfg <- resolveEvalConfig (Just (UTCTime (fromGregorian 2026 1 31) 0)) apiDefaultPolicy
      (_, results) <- execEvalModuleWithEnv cfg {maxOpenObligations = Just 10} r.tcdEntityInfo emptyEnvironment r.tcdModule
      [ () | res <- results, Reduction (Reduced _) <- [res.result] ] `shouldBe` [()]

  describe "what the other tools make of it" $ do
    it "is drawn with a way out of the part for each act or day, to what follows it" $ do
      g <- graphOf several
      [ (t.transLabel.labelAction, nameOf' g t.transTo) | t <- g.sgTransitions, t.transFrom == g.sgInitialState ]
        `shouldBe`
          [ ("", "deposit")
          , ("Buyer DOES terminate", "deposit")
          , ("Seller DOES terminate", "Fulfilled")
          , ("the last day is over: 90", "Buyer must pay WITHIN 30") ]
    it "is drawn with the last day as the deadline of a duty that has none" $ do
      timeouts <$> graphOf ["EXPIRES ON 90", "  undated"] `shouldReturn` [Just "the last day"]
      timeouts <$> graphOf ["UNTIL PARTY Buyer DOES terminate", "  undated"] `shouldReturn` []
    it "is drawn with the condition and the times of a notice and of its withdrawal, each beside its act" $ do
      g <- graphOf ["EXPIRES ON end", "  WHEN PARTY Buyer DOES `give notice` end PROVIDED end AT LEAST 10 AFTER 3 WITHIN 20", "  UNLESS PARTY Buyer DOES `withdraw` d PROVIDED d EQUALS end WITHIN 5", "    deposit"]
      T.concat (map (T.unwords . T.words . T.pack . show) g.sgTransitions) `shouldSatisfy`
        ("when Buyer DOES `give notice` end PROVIDED (end AT LEAST 10) AFTER 3 WITHIN 20, unless Buyer DOES withdraw d PROVIDED (d EQUALS end) WITHIN 5" `T.isInfixOf`)
    it "is drawn for a ban's own line too" $ do
      g <- graphOf ["PARTY Seller SHANT leak UNTIL PARTY Buyer DOES terminate"]
      [ t.transLabel.labelAction | t <- g.sgTransitions, t.transFrom == g.sgInitialState ] `shouldBe` ["", "Buyer DOES terminate"]
    it "is read out in the document, with what follows each ending" $ do
      t <- documentOf several
      for_ ["until Buyer does terminate, Seller does terminate, or the last day (90) is over", "when that ends because Buyer does terminate", "when that ends because the last day (90) is over"] \ part ->
        t `shouldSatisfy` (part `T.isInfixOf`)
    it "is an act that a running contract waits for" $ do
      r <- checked several
      [ (prettyLayout d.action.action, d.action.modal) | e@Ended {} <- everyExpr r.tcdModule, d <- waitedFor e ]
        `shouldBe` [("terminate", DMay), ("terminate", DMay)]

-- | Every form that is read, as the body of a rule.
forms :: [(String, [Text])]
forms =
  [ ("an UNTIL over a part", ["UNTIL PARTY Buyer DOES terminate", "  deposit"])
  , ("an UNTIL with what follows", ["UNTIL PARTY Buyer DOES terminate", "  deposit", "HENCE deposit"])
  , ("either of two parties", ["UNTIL PARTY Buyer DOES terminate OR PARTY Seller DOES terminate", "  deposit"])
  , ("any party", ["UNTIL ANY PARTY DOES terminate", "  deposit"])
  , ("a condition and a window", ["UNTIL PARTY Buyer DOES act PROVIDED `is a leak` act AFTER 3 WITHIN 10", "  deposit"])
  , ("a part joined in two lines", ["UNTIL PARTY Buyer DOES terminate", "  deposit", "  RAND PARTY Seller SHANT leak"])
  , ("several endings, each with its own HENCE", several)
  , ("an ending on a day", ["EXPIRES ON 90", "  deposit", "HENCE deposit"])
  , ("an ending after a length of time", ["EXPIRES AFTER 365", "  deposit"])
  , ("an ending on notice", ["EXPIRES ON end", "  WHEN PARTY Buyer DOES `give notice` end PROVIDED end AT LEAST (THE TIME OF THE ACTION PLUS 45)", "    deposit"])
  , ("a notice that can be withdrawn", ["EXPIRES ON end", "  WHEN PARTY Buyer DOES `give notice` end", "  UNLESS PARTY Buyer DOES `withdraw` end WITHIN 5", "    deposit", "HENCE deposit"])
  , ("an ending in an ending", ["UNTIL PARTY Seller DOES terminate", "  EXPIRES ON 90", "    deposit"])
  , ("an ending in an ending, with what follows it and what stands beside it",
      ["UNTIL PARTY Buyer DOES terminate", "  (UNTIL PARTY Buyer DOES leak", "     PARTY Seller MUST deliver WITHIN 30", "   HENCE deposit)", "  RAND monthly"])
  , ("an ending inside brackets, in a HENCE",
      ["PARTY Seller MUST pay WITHIN 5", "  HENCE (UNTIL PARTY Buyer DOES leak", "           PARTY Seller MUST deliver WITHIN 30", "         HENCE deposit)"])
  , ("a ban's own line", ["PARTY Seller SHANT leak UNTIL PARTY Buyer DOES terminate"])
  , ("a ban's own line, and its LEST", ["PARTY Seller SHANT leak", "  UNTIL PARTY Buyer DOES terminate", "  LEST BREACH BY Seller"])
  ]

several :: [Text]
several =
  [ "UNTIL PARTY Buyer DOES terminate HENCE deposit"
  , "UNTIL PARTY Seller DOES terminate"
  , "EXPIRES ON 90 HENCE (PARTY Buyer MUST pay WITHIN 30)"
  , "  deposit" ]

notice :: [Text]
notice =
  [ "EXPIRES ON end"
  , "  WHEN PARTY Buyer DOES `give notice` end"
  , "  UNLESS PARTY Buyer DOES `withdraw` end WITHIN 5"
  , "    undated" ]

-- | In brackets, each line as far from the first as it was.
bracketed :: [Text] -> [Text]
bracketed ls = case zipWith (<>) ("(" : repeat " ") ls of
  [] -> []
  xs -> init xs <> [last xs <> ")"]

-- | A module with the rule @c@ written so. A line that starts with @#@ is not of the
-- rule, and stands at the left.
source :: [Text] -> Text
source body = T.unlines $
  [ "DECLARE Party IS ONE OF Buyer, Seller"
  , "DECLARE Act IS ONE OF"
  , "    deliver"
  , "    pay"
  , "    terminate"
  , "    leak"
  , "    `give notice` HAS `last day` IS A NUMBER"
  , "    `withdraw` HAS `day named` IS A NUMBER"
  , ""
  , "GIVEN act IS AN Act"
  , "GIVETH A BOOLEAN"
  , "`is a leak` MEANS act EQUALS leak"
  , ""
  , "GIVETH A DEONTIC Party Act"
  , "deposit MEANS PARTY Seller MUST pay WITHIN 30"
  , ""
  , "GIVETH A DEONTIC Party Act"
  , "sale MEANS PARTY Seller MUST deliver WITHIN 10 HENCE PARTY Buyer MUST pay WITHIN 30"
  , ""
  , "@ends-because each round waits for a day of its own"
  , "GIVETH A DEONTIC Party Act"
  , "monthly MEANS PARTY Seller MUST deliver WITHIN 30 HENCE monthly LEST PARTY Seller MUST pay WITHIN 5 HENCE monthly LEST BREACH BY Seller"
  , ""
  , "GIVETH A DEONTIC Party Act"
  , "undated MEANS PARTY Seller MUST deliver LEST BREACH BY Seller"
  , ""
  , "GIVETH A DEONTIC Party Act"
  , "c MEANS" ] <> [ maybe ("  " <> l) (\ own -> if "TRACE" `T.isPrefixOf` own then l else own) (T.stripPrefix "#" l) | l <- body ]

-- | The line of the first line of the rule @c@'s body, counting from 1.
bodyLine :: Int
bodyLine = length (T.lines (source [])) + 1

checked :: [Text] -> IO TypeCheckWithDepsResult
checked body = checkedText (source body)

withoutErrors :: [Text] -> IO TypeCheckWithDepsResult
withoutErrors body = do
  r <- checked body
  [ prettyCheckErrorWithContext e | e <- r.tcdErrors, severity e == SError ] `shouldBe` []
  pure r

checkedText :: Text -> IO TypeCheckWithDepsResult
checkedText src = case checkWithImports (vfsFromList []) src of
  Left errs -> fail ("does not check: " <> show errs)
  Right r   -> pure r

-- | What a rule @c@ has become after these events, and the notes of the run.
answers :: [Text] -> [Text] -> IO (Text, [Text])
answers body events = do
  results <- ran (source (body <> ["", "#TRACE c AT 0 WITH"]) <> T.unlines (map ("  " <>) events))
  case results of
    [r] -> pure r
    rs  -> fail ("expected one answer, got " <> show (length rs))

-- | Each answer of a module, as it prints, and its notes.
ran :: Text -> IO [(Text, [Text])]
ran src = do
  r <- checkedText src
  cfg <- resolveEvalConfig (Just (UTCTime (fromGregorian 2026 1 31) 0)) apiDefaultPolicy
  (_, results) <- execEvalModuleWithEnv cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
  for results \ res -> case res.result of
    Reduction (Reduced nf) -> pure (prettyNFText nf, res.notes)
    other                  -> fail (T.unpack (prettyEvalDirectiveResult res) <> show other)

readCases :: IO Text
readCases = do
  here <- doesFileExist "test/golden/endings-cases.l4"
  decodeUtf8 <$> BS.readFile (if here then "test/golden/endings-cases.l4" else "jl4-core/test/golden/endings-cases.l4")

-- | What is wanted of each #EVAL of the cases: the comment above it.
expectations :: [Text] -> [Text]
expectations = go ""
  where
    go _ [] = []
    go want (l : ls)
      | Just w <- T.stripPrefix "-- " l = go w ls
      | "#EVAL " `T.isPrefixOf` l       = want : go want ls
      | otherwise                       = go want ls

agrees :: Text -> Text -> Bool
agrees want text = case T.words want of
  ["FULFILLED"]   -> text == "FULFILLED"
  ["BREACH", day] -> "DEONTIC BREACHED" `T.isPrefixOf` text && any (onDay day) ["AT ", "which was at ", "violation was at "]
  _               -> text /= "FULFILLED" && not ("DEONTIC BREACHED" `T.isPrefixOf` text)
  where
    onDay day said = or [ T.takeWhile isDigit (T.drop (T.length said) rest) == day | (_, rest) <- T.breakOnAll said flat ]
    flat = T.unwords (T.words text)

-- | No error. What is only said is for the tests of what is said.
clean :: [Text] -> IO ()
clean body = errorsOf body `shouldReturn` []

errorsOf :: [Text] -> IO [Text]
errorsOf body = codes ((== SError) . severity) body

codes :: (CheckErrorWithContext -> Bool) -> [Text] -> IO [Text]
codes keep body = case checkWithImports (vfsFromList []) (source body) of
  Left errs -> pure (take 1 [ if "has no value here" `T.isInfixOf` t || "could not find a definition" `T.isInfixOf` t then "check/unknown-identifier" else if "EXPIRES" `T.isInfixOf` t then "check/last-day-not-a-day" else t | t <- [T.pack (show errs)] ])
  Right r   -> pure [ checkErrorCode e.kind | e <- r.tcdErrors, keep e ]

-- | What the checker says of a rule @c@, by code, of the endings and of a @LEST@
-- out of reach. The rule @undated@ is in every module, and is left out unless @c@
-- names it.
-- | Rules @n0@ to @n<depth>@ where each is @fanOut@ copies of the next joined with RAND and the last is
-- @leaf@, as lines for 'source' that stand after the rule @c@.
sharedChain :: Int -> Int -> Text -> [Text]
sharedChain = sharedChainWith []

-- | The same, with these lines after each rule that is not the last.
sharedChainWith :: [Text] -> Int -> Int -> Text -> [Text]
sharedChainWith extra fanOut depth leaf =
  concat
    [ [ "", "#GIVETH A DEONTIC Party Act", "#n" <> n i <> " MEANS " <> T.intercalate " RAND " (replicate fanOut ("(n" <> n (i + 1) <> ")")) ] <> extra
    | i <- [0 .. depth - 1] ]
  <> [ "", "#GIVETH A DEONTIC Party Act", "#n" <> n depth <> " MEANS " <> leaf ]
  where n = T.pack . show

-- | An action that must finish in this many seconds, forced to the end: a check that does not is a failure, not a hang.
within :: Int -> IO [a] -> IO [a]
within secs act = do
  r <- timeout (secs * 1000000) (act >>= \ xs -> evaluate (length xs) >> pure xs)
  maybe (expectationFailure ("did not finish in " <> show secs <> " seconds") >> pure []) pure r

kinds :: [Text] -> IO [Text]
kinds body = do
  r <- withoutErrors body
  pure [ checkErrorCode e.kind | e <- r.tcdErrors, about e ]
  where
    about e = case e.kind of
      CheckWarning (EndingRemark _) -> True
      CheckWarning (LestWithoutDeadline {}) -> any ("undated" `T.isInfixOf`) body
      _ -> False

-- | The message of each notice with this code, as the checker prints it.
messagesOf :: Text -> [Text] -> IO [Text]
messagesOf code body = do
  r <- withoutErrors body
  pure [ T.unlines (prettyCheckErrorWithContext e) | e <- r.tcdErrors, checkErrorCode e.kind == code ]

noticesOf :: [Text] -> IO [EndingNotice]
noticesOf body = do
  r <- withoutErrors body
  pure [ n | MkCheckErrorWithContext {kind = CheckWarning (EndingRemark n)} <- r.tcdErrors ]

sameText :: [Text] -> IO ()
sameText body = case execProgramParser uri src of
  Left errs    -> expectationFailure (show errs)
  Right (m, _) -> either (expectationFailure . show) (`shouldBe` src) (exactprint m)
  where src = source body

readsBack :: [Text] -> IO ()
readsBack = readsBackText . source

readsBackText :: Text -> IO ()
readsBackText src = do
  r <- checkedText src
  let printed = prettyLayout r.tcdModule
  again <- checkedText printed
  [ prettyCheckErrorWithContext e | e <- again.tcdErrors, severity e == SError ] `shouldBe` []
  prettyLayout again.tcdModule `shouldBe` printed
  endedIn again.tcdModule `shouldBe` endedIn r.tcdModule
  where
    -- what each ending ends, and what follows it
    endedIn m = [ (map (fmap prettyLayout . endingHence) ends, prettyLayout part, fmap prettyLayout next) | Ended _ ends part next <- everyExpr m ]

everyExpr :: Module Resolved -> [Expr Resolved]
everyExpr = Optics.toListOf (Optics.gplate @(Expr Resolved) Optics.% Optics.cosmosOf (Optics.gplate @(Expr Resolved)))

-- | The state graph of the rule @c@.
graphOf :: [Text] -> IO SG.StateGraph
graphOf body = do
  r <- checked body
  case [ g | g <- SG.extractStateGraphs r.tcdModule, g.sgName == "c" ] of
    [g] -> pure g
    gs  -> fail ("expected one graph of c, got " <> show (length gs))

nameOf' :: SG.StateGraph -> SG.StateId -> Text
nameOf' g sid = T.concat [ st.stateName | st <- g.sgStates, st.stateId == sid ]

timeouts :: SG.StateGraph -> [Maybe Text]
timeouts g = [ t.transLabel.labelDeadline | t <- g.sgTransitions, t.transLabel.labelAction == "timeout" ]

-- | The exported document, 'show'n, without the marks round the renderer's own
-- words ('L4.Nlg.markFrame') and without backticks, which every writer strips.
documentOf :: [Text] -> IO Text
documentOf body = do
  r <- checked body
  pure (foldr (`T.replace` "") (T.pack (show (buildDocument defaultExportConfig r.tcdModule []))) ["\\64976\\&", "\\64977\\&", "\\64976", "\\64977", "`"])

endedOf :: [Text] -> IO (Expr Resolved)
endedOf body = do
  r <- checked body
  case [ e | e@Ended {} <- everyExpr r.tcdModule ] of
    e : _ -> pure e
    []    -> fail "no ending in the checked module"

-- | How many LESTs of the module are said to be out of reach.
unreached :: [Text] -> IO Int
unreached body = do
  r <- withoutErrors body
  pure (length [ () | e <- r.tcdErrors, CheckWarning (LestWithoutDeadline {}) <- [e.kind] ])

refuses :: String -> [Text] -> (Int, Int) -> Text -> Text -> Spec
refuses what body (line, column) code says = it what $ case execProgramParser uri (source body) of
  Right _ -> expectationFailure "it was read"
  Left errs -> case toList errs of
    e : _ -> do
      e.code `shouldBe` code
      e.message `shouldSatisfy` (says `T.isInfixOf`) . T.unwords . T.words
      (e.range.start.line, e.range.start.column) `shouldBe` (bodyLine + line, 3 + column)
    [] -> expectationFailure "refused without an error"

uri :: NormalizedUri
uri = toNormalizedUri (Uri "file:///endings.l4")

-- | A file of the repository, whether the suite runs from the root or from @jl4-core@.
repoFile :: FilePath -> IO Text
repoFile path = do
  here <- doesFileExist path
  decodeUtf8 <$> BS.readFile (if here then path else "../" <> path)

-- | The error messages of a module, or of its failure to check.
errorsOfText :: Text -> IO [Text]
errorsOfText src = pure case checkWithImports (vfsFromList []) src of
  Left errs -> errs
  Right r   -> [ T.unlines (prettyCheckErrorWithContext e) | e <- r.tcdErrors, severity e == SError ]

-- | The lines of each @```l4@ block.
fencedBlocks :: [Text] -> [[Text]]
fencedBlocks = \ case
  []                       -> []
  l : ls | "```l4" `T.isPrefixOf` l -> let (b, rest) = break ("```" `T.isPrefixOf`) ls in b : fencedBlocks (drop 1 rest)
         | otherwise       -> fencedBlocks ls

-- | The module with the ROR of a notice replaced by what the notice prints, by what it is.
-- The range of an ROR in brackets includes them, and they stay: they are what keeps a
-- @RAND@ or a @LEST@ after it beside it.
pastes :: Text -> EndingNotice -> [(Text, Text)]
pastes src n = case (n.ror, n.others) of
  (Just whole, others') ->
    let inBrackets = wrapped (slice whole)
        (open, close) = if inBrackets then ("(", ")") else ("", "")
        col = whole.start.column + T.length open
        pasteIn new = replaced whole (open <> new <> close)
    in [ ("the LEST form at line " <> lineOf whole, pasteIn (block col ls)) | LestPrinted ls <- [n.lestAdvice] ]
       <> [ ("the heading at line " <> lineOf whole, pasteIn (h <> "\n" <> underIt col other))
          | Just h <- [n.heading], [Just other] <- [others'] ]
  _ -> []
  where
    lineOf r = T.pack (show r.start.line)
    -- the text of a range: lines and columns count from 1, and the end is the place after the last character
    offsetOf p = sum [ T.length l + 1 | l <- take (p.line - 1) (T.splitOn "\n" src) ] + p.column - 1
    slice r = T.take (offsetOf r.end - offsetOf r.start) (T.drop (offsetOf r.start) src)
    replaced r new = T.take (offsetOf r.start) src <> new <> T.drop (offsetOf r.end) src
    -- one pair of brackets round the whole of it, and not two round its parts
    wrapped t = "(" `T.isPrefixOf` t && ")" `T.isSuffixOf` t && closes (T.unpack t) (0 :: Int) (0 :: Int) == Just (T.length t - 1)
    closes str depth at = case str of
      []         -> Nothing
      '(' : rest -> closes rest (depth + 1) (at + 1)
      ')' : rest | depth == 1 -> Just at
                 | otherwise  -> closes rest (depth - 1) (at + 1)
      _ : rest   -> closes rest depth (at + 1)
    -- the first line is at the column of what it replaces, and the others keep their indentation from it
    block col = \ case
      []         -> ""
      l : rest   -> T.intercalate "\n" (l : map (T.replicate (col - 1) " " <>) rest)
    -- the other side, with its first line two columns right of the heading, and its later lines
    -- moved by as much as the first: the lines of a layout keep their place against it
    underIt col other = case T.lines (slice other) of
      []         -> ""
      l : rest   -> T.intercalate "\n" ((T.replicate (col + 1) " " <> l) : map (moveBy (col + 2 - other.start.column)) rest)
    moveBy k l
      | k >= 0    = T.replicate k " " <> l
      | otherwise = T.drop (min (negate k) (T.length (T.takeWhile (== ' ') l))) l
