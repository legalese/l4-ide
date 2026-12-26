{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}

-- | The lines that end a running part of a contract, @UNTIL@ and @EXPIRES@
-- (specs/todo/UNTIL-SPEC.md): what is read and what is refused, that what is read
-- is written back as it was, and what the checker says of it. Running them is not
-- tested here.
module EndingsSpec (spec) where

import Base

import qualified Data.Text as T
import L4.API.VirtualFS (checkWithImports, vfsFromList)
import L4.ExactPrint (exactprint)
import L4.Export.Document (buildDocument, defaultExportConfig)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.Lint.Endings (EndingNotice (..))
import L4.Parser (PError (..), execProgramParser)
import L4.Parser.SrcSpan (SrcPos (..), SrcSpan (..))
import L4.Print (prettyLayout)
import qualified L4.StateGraph as SG
import L4.Syntax
import L4.TypeCheck (prettyCheckErrorWithContext)
import L4.TypeCheck.Types (CheckError (..), CheckErrorWithContext (..), CheckWarning (..), checkErrorCode, severity, Severity (..))
import qualified Optics
import Test.Hspec

spec :: Spec
spec = do
  describe "what is read" $ do
    for_ forms \ (what, lines') -> do
      it ("checks: " <> what) $ clean lines'
      it ("is written back as it was: " <> what) $ sameText lines'
      it ("is printed so that it reads back the same: " <> what) $ readsBack lines'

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
        , "  WHEN PARTY Buyer DOES `give notice` end PROVIDED end AT LEAST (THE INSTANT PLUS 45)"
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
    refuses "a second HENCE" ["UNTIL PARTY Buyer DOES terminate HENCE deposit", "  sale", "HENCE deposit"] (2, 0) "parse/ending-hence-unclear" "already has a HENCE"
    it "a last day that is no day" $
      errorsOf ["EXPIRES ON \"soon\"", "  sale"] `shouldReturn` ["check/last-day-not-a-day"]
    it "a length that is no length" $
      errorsOf ["EXPIRES AFTER TRUE", "  sale"] `shouldReturn` ["check/last-day-not-a-day"]

  describe "what the checker says" $ do
    it "names the price that is dropped, and shows the clause to write beside the part" $ do
      ns <- noticesOf ["UNTIL PARTY Buyer DOES terminate", "  PARTY Seller MUST deliver WITHIN 10 HENCE PARTY Buyer MUST pay WITHIN 30"]
      [ (n.after, n.duty, n.beside) | n@PerformanceUnpaid {} <- ns ] `shouldBe`
        [("PARTY Seller DOES deliver", "PARTY Buyer MUST pay WITHIN 30", "PARTY Seller MAY deliver HENCE PARTY Buyer MUST pay WITHIN 30")]
    it "the clause it shows checks, and is not itself warned of" $
      noticesOf
        [ "(UNTIL PARTY Buyer DOES terminate"
        , "   PARTY Seller MUST deliver WITHIN 10)"
        , "RAND PARTY Seller MAY deliver HENCE PARTY Buyer MUST pay WITHIN 30" ] `shouldReturn` []
    it "finds the price through the name of the part" $
      kinds ["UNTIL PARTY Buyer DOES terminate", "  sale"] `shouldReturn` ["lint/ending-drops-a-duty"]
    it "says nothing of the same party's next duty" $
      kinds ["UNTIL PARTY Buyer DOES terminate", "  PARTY Seller MUST deliver WITHIN 10 HENCE PARTY Seller MUST deliver WITHIN 20"] `shouldReturn` []
    it "says nothing of a duty after a failure, which is kept" $
      kinds ["UNTIL PARTY Buyer DOES terminate", "  PARTY Seller MUST deliver WITHIN 10 LEST PARTY Seller MUST pay WITHIN 30"] `shouldReturn` []
    it "says that a second instalment of damages is dropped, and shows the two side by side" $ do
      ns <- noticesOf ["UNTIL PARTY Buyer DOES terminate", "  PARTY Seller MUST deliver WITHIN 10 LEST PARTY Seller MUST pay WITHIN 30 HENCE PARTY Seller MUST pay WITHIN 60"]
      [ (n.after, n.duty, n.beside) | n@InstalmentDropped {} <- ns ] `shouldBe`
        [("PARTY Seller DOES pay", "PARTY Seller MUST pay WITHIN 60", "PARTY Seller MUST pay WITHIN 30 RAND PARTY Seller MUST pay WITHIN 60")]
    it "says nothing of a cure that leads back into the contract" $
      kinds ["UNTIL PARTY Buyer DOES terminate", "  monthly"] `shouldReturn` []
    it "says that what follows an inner ending is dropped, and shows a clause for it" $ do
      ns <- noticesOf ["UNTIL PARTY Seller DOES terminate", "  UNTIL PARTY Buyer DOES terminate", "    PARTY Seller MUST deliver WITHIN 10", "  HENCE deposit"]
      [ (n.follows, n.beside) | n@FollowsDropped {} <- ns ] `shouldBe` [("deposit", "PARTY Buyer MAY terminate HENCE deposit")]
    it "says that a time on an ending line does not end the part" $
      kinds ["UNTIL PARTY Buyer DOES terminate WITHIN 10", "  PARTY Seller MUST deliver WITHIN 60"] `shouldReturn` ["lint/time-on-an-ending-line"]
    it "says nothing of the time to withdraw a notice in" $
      kinds ["EXPIRES ON end", "  WHEN PARTY Buyer DOES `give notice` end", "  UNLESS PARTY Buyer DOES `withdraw` end WITHIN 5", "    PARTY Seller MUST deliver WITHIN 60"] `shouldReturn` []
    it "warns of a ban on the act that ends the part it is in" $
      kinds ["UNTIL PARTY Seller DOES leak", "  PARTY Seller SHANT leak"] `shouldReturn` ["lint/ending-act-is-forbidden"]
    it "says nothing of the recipe that keeps the ban" $
      kinds ["PARTY Seller SHANT act PROVIDED `is a leak` act", "  UNTIL PARTY Seller DOES act PROVIDED NOT `is a leak` act"] `shouldReturn` []
    it "warns of a misspelt act, which any act would match" $
      kinds ["UNTIL PARTY Buyer DOES termnate", "  PARTY Seller MUST deliver WITHIN 60"] `shouldReturn` ["lint/ending-names-no-act"]
    it "says nothing where the name is asked about" $
      kinds ["UNTIL PARTY Buyer DOES act PROVIDED `is a leak` act", "  PARTY Seller MUST deliver WITHIN 60"] `shouldReturn` []
    it "names UNTIL where a contract is left by an ROR" $ do
      ns <- noticesOf ["(PARTY Seller MUST deliver WITHIN 10) ROR PARTY Buyer MAY terminate"]
      [ n.heading | n@ExitByRor {} <- ns ] `shouldBe` ["UNTIL PARTY Buyer DOES terminate"]
    it "says nothing of an ROR of two duties, or of a permission that leads on" $ do
      kinds ["(PARTY Seller MUST deliver WITHIN 10) ROR PARTY Seller MUST pay WITHIN 10"] `shouldReturn` []
      kinds ["(PARTY Seller MUST deliver WITHIN 10) ROR PARTY Buyer MAY terminate HENCE deposit"] `shouldReturn` []

  describe "a LEST with no WITHIN" $ do
    it "is out of reach under UNTIL" $
      kinds ["UNTIL PARTY Buyer DOES terminate", "  undated"] `shouldReturn` ["lint/lest-without-deadline"]
    it "is reached on the last day of an EXPIRES, written there or by name" $ do
      kinds ["EXPIRES ON 90", "  PARTY Seller MUST deliver LEST BREACH BY Seller"] `shouldReturn` ["lint/lest-without-deadline" | False]
      kinds ["EXPIRES ON 90", "  undated"] `shouldReturn` []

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
  , ("an ending on notice", ["EXPIRES ON end", "  WHEN PARTY Buyer DOES `give notice` end PROVIDED end AT LEAST (THE INSTANT PLUS 45)", "    deposit"])
  , ("a notice that can be withdrawn", ["EXPIRES ON end", "  WHEN PARTY Buyer DOES `give notice` end", "  UNLESS PARTY Buyer DOES `withdraw` end WITHIN 5", "    deposit", "HENCE deposit"])
  , ("an ending in an ending", ["UNTIL PARTY Seller DOES terminate", "  EXPIRES ON 90", "    deposit"])
  , ("a ban's own line", ["PARTY Seller SHANT leak UNTIL PARTY Buyer DOES terminate"])
  , ("a ban's own line, and its LEST", ["PARTY Seller SHANT leak", "  UNTIL PARTY Buyer DOES terminate", "  LEST BREACH BY Seller"])
  ]

several :: [Text]
several =
  [ "UNTIL PARTY Buyer DOES terminate HENCE deposit"
  , "UNTIL PARTY Seller DOES terminate"
  , "EXPIRES ON 90 HENCE (PARTY Buyer MUST pay WITHIN 30)"
  , "  deposit" ]

-- | A module with the rule @c@ written so.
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
  , "c MEANS" ] <> map ("  " <>) body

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
kinds :: [Text] -> IO [Text]
kinds body = do
  r <- withoutErrors body
  pure [ checkErrorCode e.kind | e <- r.tcdErrors, about e ]
  where
    about e = case e.kind of
      CheckWarning (EndingRemark _) -> True
      CheckWarning (LestWithoutDeadline {}) -> any ("undated" `T.isInfixOf`) body
      _ -> False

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
readsBack body = do
  r <- checked body
  let printed = prettyLayout r.tcdModule
  again <- checkedText printed
  [ prettyCheckErrorWithContext e | e <- again.tcdErrors, severity e == SError ] `shouldBe` []
  prettyLayout again.tcdModule `shouldBe` printed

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
