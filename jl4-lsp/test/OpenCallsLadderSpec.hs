{-# LANGUAGE OverloadedRecordDot #-}
-- | The editor's ladder draws a call of another rule of the file open: the call
-- carries the rule's body, with the call's arguments in place, drawn in the
-- caller's ladder ('V.App' and 'V.UBoolVar' @expansion@). The service's ladder
-- does not. Both editor ladders (the language server's and the browser's) draw
-- the same calls alike, name each as written, and say where the rule starts.
-- They open the rules of the files the file imports too (not the libraries'),
-- and read a CONSIDER of a value the rule works out through to what the value
-- depends on. The rule a call drawn open calls opens in a tab of its own.
module OpenCallsLadderSpec (spec, editorLadders, ruleNamed) where

import Control.Exception (evaluate)
import qualified Data.Aeson as Aeson
import Data.Foldable (for_)
import Data.Traversable (for)
import qualified Data.List as List
import qualified Data.Text as T
import qualified Data.Text.IO as T
import System.Timeout (timeout)

import Language.LSP.Protocol.Types (VersionedTextDocumentIdentifier (..), fromNormalizedUri, getUri, toNormalizedUri)

import L4.Syntax (AppForm (..), Decide (..), Module (..), Resolved, Section (..), TopDecl (..), getActual, rawName, rawNameToText)
import qualified L4.Viz.Ladder as Core
import L4.Viz.Lanes (missingCasesFrom)
import qualified L4.Viz.VizExpr as V
import LSP.L4.Actions (drawRuleTab, importsOf, ruleOfTab, vizConfigOf)
import LSP.L4.Rules (TypeCheckResult (..), moduleUriOf)
import qualified LSP.L4.Viz.Ladder as Ladder

import CheckSource (checkSource, checkSourceBeside)

import Test.Hspec

spec :: Spec
spec = describe "a call of another rule of the file" $ do
  source <- runIO (T.readFile fixture)

  it "is drawn open in the editor, the call's arguments in the rule's place" $ do
    (ver, tc) <- checkSource "open-calls" source
    for_ (editorLadders ver tc) \ ladder -> do
      f <- either (fail . T.unpack) pure (ladder readingRoom)
      drawn f.body `shouldBe`
        [ Opened "reader `is in good standing`"
            [ Asked "reader's `has paid the annual fee`"
            , Asked "reader's `owes a late fine`"
            ]
        , Opened "`may borrow rare books` OF reader"
            [ Opened "`is a long-standing member` reader"
                [ Asked "(reader's `years of membership`) AT LEAST 5" ]
            , Asked "reader's `holds a guest pass`"
            ]
        , Asked "`the reading room is open`"
        ]

  it "is one box in the service's ladder, as it always was" $ do
    (ver, tc) <- checkSource "open-calls" source
    d <- maybe (fail "no rule") pure (ruleNamed tc readingRoom)
    (info, _) <- either (fail . T.unpack . Ladder.prettyPrintVizError) pure
      (Ladder.doVisualize d (Ladder.mkVizConfig ver tc.module' tc.substitution False))
    core <- either (fail . T.unpack . Core.prettyPrintVizError) pure
      (Core.visualizeByNameWithCases (missingCasesFrom tc.infos) (toNormalizedUri ver._uri) "" 0 tc.module' tc.substitution False readingRoom)
    for_ [info.funDecl, core.funDecl] \ f ->
      [ d' | d'@(Opened {}) <- drawn f.body ] `shouldBe` []

  it "is not drawn open inside itself" $ do
    (ver, tc) <- checkSource "open-calls" source
    for_ (editorLadders ver tc) \ ladder -> do
      own <- either (fail . T.unpack) pure (ladder "`is even`")
      [ d' | d'@(Opened {}) <- everything (drawn own.body) ] `shouldBe` []
      caller <- either (fail . T.unpack) pure (ladder "`is an even day`")
      [ (n, everything inner) | Opened n inner <- drawn caller.body ]
        `shouldBe` [("`is even` n", [Asked "n EQUALS 0", Asked "`is even` (n MINUS 1)"])]

  it "gives each box inside an opened call an atom of its own, alike in both editor ladders" $ do
    (ver, tc) <- checkSource "open-calls" source
    [ide, core] <- traverse (\ l -> either (fail . T.unpack) pure (l readingRoom)) (editorLadders ver tc)
    let ids = atomIds ide.body
    length ids `shouldBe` 8
    List.nub ids `shouldBe` ids
    atomIds core.body `shouldBe` ids

  it "says the line the rule starts on, and its head as written" $ do
    (ver, tc) <- checkSource "open-calls" source
    let given = case [ i | (i, l) <- zip [1 ..] (T.lines source), "GIVEN reader" `T.isPrefixOf` l ] of
          [i] -> Just i
          _ -> Nothing
    given `shouldSatisfy` (/= Nothing)
    for_ (editorLadders ver tc) \ ladder -> do
      f <- either (fail . T.unpack) pure (ladder readingRoom)
      f.fnLine `shouldBe` given
      f.fnHead `shouldBe` Just "`may enter the reading room` OF reader, `the reading room is open`"

  it "stops drawing calls open at the budget, however they nest" $ do
    -- each rule draws its argument twice: drawn out, 2^16 boxes
    let rule i = T.unlines
          [ "GIVEN x IS A BOOLEAN", "GIVETH A BOOLEAN"
          , "`twice " <> tshow i <> "` x MEANS x AND x", "" ]
        chain = foldr (\ i inner -> "`twice " <> tshow i <> "` (" <> inner <> ")") "p" [1 .. 16 :: Int]
        src = T.concat (map rule [1 .. 16 :: Int])
          <> T.unlines ["GIVEN p IS A BOOLEAN", "GIVETH A BOOLEAN", "`the top rule` MEANS " <> chain]
    (ver, tc) <- checkSource "open-calls-budget" src
    for_ (editorLadders ver tc) \ ladder -> do
      drawnInTime <- timeout 30_000_000 (evaluate (either (const Nothing) (Just . inCalls . (.body)) (ladder "`the top rule`")))
      case drawnInTime of
        Nothing -> expectationFailure "took more than 30 seconds"
        Just Nothing -> expectationFailure "not drawn"
        Just (Just n) -> n `shouldSatisfy` (\ k -> k > 0 && k <= Core.callExpansionBudget)

  it "writes and reads an opened call as JSON" $ do
    (ver, tc) <- checkSource "open-calls" source
    for_ (editorLadders ver tc) \ ladder -> do
      f <- either (fail . T.unpack) pure (ladder readingRoom)
      Aeson.decode (Aeson.encode f) `shouldBe` Just f

  describe "opens in a tab of its own" $ do
    it "the rule each call drawn open calls, found again by its name after an edit" $ do
      (ver, tc) <- checkSource "open-calls" source
      (info, st) <- editorDrawing ver tc readingRoom
      let calls = openedBoxes info.funDecl.body
      map snd calls `shouldBe`
        ["reader `is in good standing`", "`may borrow rare books` OF reader", "`is a long-standing member` reader"]
      names <- for calls \ (box, _) -> do
        u <- maybe (fail "no rule for the call") pure (Ladder.calledRule st box)
        (ruleTc, rule) <- maybe (fail "no rule of that unique") pure (ruleOfTab (Left u) tc)
        moduleUriOf ruleTc `shouldBe` toNormalizedUri ver._uri
        (_, name, _) <- either (fail . T.unpack) pure (drawRuleTab ver ruleTc rule False)
        fmap (nameOf . snd) (ruleOfTab (Right name) tc) `shouldBe` Just (nameOf rule)
        pure name
      names `shouldBe` ["`is in good standing`", "`may borrow rare books`", "`is a long-standing member`"]

    it "a rule of an imported file, drawn from that file" $ do
      (ver, tc) <- checkSourceBeside [("lending-terms", lendingTerms)] "lending" lending
      (info, st) <- editorDrawing ver tc "`the visitor may borrow rare books`"
      box <- case openedBoxes info.funDecl.body of
        [(b, _)] -> pure b
        other -> fail ("expected one call drawn open, got " <> show other)
      u <- maybe (fail "no rule for the call") pure (Ladder.calledRule st box)
      (ruleTc, rule) <- maybe (fail "no rule of that unique") pure (ruleOfTab (Left u) tc)
      let ruleDoc = VersionedTextDocumentIdentifier (fromNormalizedUri (moduleUriOf ruleTc)) 0
      getUri ruleDoc._uri `shouldSatisfy` T.isSuffixOf "lending-terms.l4"
      (graph, name, _) <- either (fail . T.unpack) pure (drawRuleTab ruleDoc ruleTc rule False)
      name `shouldBe` "`may borrow rare books under`"
      graph `shouldSatisfy` \ g -> T.isInfixOf "lending-terms.l4" (T.pack (show (Aeson.encode g)))

    it "nothing for a box that is not a call drawn open" $ do
      (ver, tc) <- checkSource "open-calls" source
      (info, st) <- editorDrawing ver tc readingRoom
      let opened = map fst (openedBoxes info.funDecl.body)
      [ i | i <- [0 .. 200], i `notElem` opened, Just _ <- [Ladder.calledRule st i] ] `shouldBe` []

  it "opens a rule of an imported file, called with records, but not a library's" $ do
    (ver, tc) <- checkSourceBeside [("lending-terms", lendingTerms)] "lending" lending
    for_ (editorLadders ver tc) \ ladder -> do
      f <- either (fail . T.unpack) pure (ladder "`the visitor may borrow rare books`")
      outline f.body `shouldBe`
        [ "AND"
        , "  [member `may borrow rare books under` policy] OPEN"
        , "      OR"
        , "        [years AT LEAST 5]"
        , "        [`guest pass`]"
        , "  [even OF years]"
        ]

  it "reads a CONSIDER of a WHERE value through to what the value depends on" $ do
    (ver, tc) <- checkSourceBeside [("lending-terms", lendingTerms)] "lending" lending
    for_ (editorLadders ver tc) \ ladder -> do
      f <- either (fail . T.unpack) pure (ladder "`the loan is overdue`")
      outline f.body `shouldBe`
        [ "CONSIDER `day the book was renewed`"
        , "  WHEN NOTHING"
        , "    CONSIDER `day the book was borrowed`"
        , "      WHEN NOTHING"
        , "        FALSE"
        , "      WHEN JUST borrowed"
        , "        [`day of return` GREATER THAN (borrowed PLUS 21)]"
        , "  WHEN JUST renewed"
        , "    CONSIDER `day the book was borrowed`"
        , "      WHEN NOTHING"
        , "        [`day of return` GREATER THAN (renewed PLUS 21)]"
        , "      WHEN JUST borrowed"
        , "        [`day of return` GREATER THAN (`the later of` OF (borrowed PLUS 21), (renewed PLUS 21))]"
        ]

  it "reads a CONSIDER of a call of a rule through to what the rule depends on" $ do
    (ver, tc) <- checkSourceBeside [("lending-terms", lendingTerms)] "lending" lending
    for_ (editorLadders ver tc) \ ladder -> do
      f <- either (fail . T.unpack) pure (ladder "`the book came back late`")
      outline f.body `shouldBe`
        [ "CONSIDER `day the book was borrowed`"
        , "  WHEN NOTHING"
        , "    FALSE"
        , "  WHEN JUST borrowed"
        , "    [`day of return` GREATER THAN (borrowed PLUS 21)]"
        ]

  it "reads a CONSIDER of a number a rule works out through to the arm each number takes" $ do
    (ver, tc) <- checkSourceBeside [("lending-terms", lendingTerms)] "lending" lending
    for_ (editorLadders ver tc) \ ladder -> do
      f <- either (fail . T.unpack) pure (ladder "`may use the archive`")
      outline f.body `shouldBe`
        [ "BRANCH"
        , "  IF"
        , "    [years AT LEAST 10]"
        , "  THEN"
        , "    TRUE"
        , "  IF"
        , "    [years AT LEAST 5]"
        , "  THEN"
        , "    [`guest pass`]"
        , "  OTHERWISE"
        , "    FALSE"
        ]

  it "leaves a CONSIDER of a value alone in the service's ladder" $ do
    (ver, tc) <- checkSourceBeside [("lending-terms", lendingTerms)] "lending" lending
    d <- maybe (fail "no rule") pure (ruleNamed tc "`the loan is overdue`")
    (info, _) <- either (fail . T.unpack . Ladder.prettyPrintVizError) pure
      (Ladder.doVisualize d (Ladder.mkVizConfig ver tc.module' tc.substitution False))
    take 1 (outline info.funDecl.body) `shouldBe` ["CONSIDER `due day`"]

fixture :: FilePath
fixture = "../jl4/examples/ok/ladder-helper-calls.l4"

readingRoom :: T.Text
readingRoom = "`may enter the reading room`"

-- | A file of lending terms, and a file that imports it: calls of its rules
-- with records, a library's rule, and CONSIDERs of values the rules work out.
lendingTerms, lending :: T.Text
lendingTerms = T.unlines
  [ "DECLARE Member HAS"
  , "    `years of membership` IS A NUMBER"
  , "    `holds a guest pass` IS A BOOLEAN"
  , ""
  , "DECLARE Policy HAS"
  , "    `years for long-standing members` IS A NUMBER"
  , ""
  , "GIVEN member IS A Member"
  , "      policy IS A Policy"
  , "GIVETH A BOOLEAN"
  , "member `may borrow rare books under` policy MEANS"
  , "        member's `years of membership` AT LEAST policy's `years for long-standing members`"
  , "    OR  member's `holds a guest pass`"
  ]
lending = T.unlines
  [ "IMPORT prelude"
  , "IMPORT `lending-terms`"
  , ""
  , "GIVEN years IS A NUMBER"
  , "      `guest pass` IS A BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`the visitor may borrow rare books` MEANS"
  , "        (Member WITH `years of membership` IS years, `holds a guest pass` IS `guest pass`) `may borrow rare books under` (Policy WITH `years for long-standing members` IS 5)"
  , "    AND even years"
  , ""
  , "GIVEN a IS A NUMBER"
  , "      b IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`the later of` a b MEANS IF a AT LEAST b THEN a ELSE b"
  , ""
  , "GIVEN `day of return` IS A NUMBER"
  , "      `day the book was borrowed` IS A MAYBE NUMBER"
  , "      `day the book was renewed` IS A MAYBE NUMBER"
  , "GIVETH A BOOLEAN"
  , "`the loan is overdue` MEANS"
  , "    CONSIDER `due day`"
  , "        WHEN NOTHING THEN FALSE"
  , "        WHEN JUST due THEN `day of return` GREATER THAN due"
  , "    WHERE"
  , "        `three weeks after borrowing` MEANS"
  , "            CONSIDER `day the book was borrowed`"
  , "                WHEN NOTHING THEN NOTHING"
  , "                WHEN JUST borrowed THEN JUST (borrowed PLUS 21)"
  , "        `due day` MEANS"
  , "            CONSIDER `day the book was renewed`"
  , "                WHEN NOTHING THEN `three weeks after borrowing`"
  , "                WHEN JUST renewed THEN"
  , "                    CONSIDER `three weeks after borrowing`"
  , "                        WHEN NOTHING THEN JUST (renewed PLUS 21)"
  , "                        WHEN JUST borrowed THEN JUST (`the later of` borrowed (renewed PLUS 21))"
  , ""
  , "GIVEN `day the book was borrowed` IS A MAYBE NUMBER"
  , "GIVETH A MAYBE NUMBER"
  , "`the day the loan is due` `day the book was borrowed` MEANS"
  , "    CONSIDER `day the book was borrowed`"
  , "        WHEN NOTHING THEN NOTHING"
  , "        WHEN JUST borrowed THEN JUST (borrowed PLUS 21)"
  , ""
  , "GIVEN `day of return` IS A NUMBER"
  , "      `day the book was borrowed` IS A MAYBE NUMBER"
  , "GIVETH A BOOLEAN"
  , "`the book came back late` MEANS"
  , "    CONSIDER `the day the loan is due` `day the book was borrowed`"
  , "        WHEN NOTHING THEN FALSE"
  , "        WHEN JUST due THEN `day of return` GREATER THAN due"
  , ""
  , "GIVEN years IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`the membership tier for` years MEANS"
  , "    BRANCH"
  , "        IF years AT LEAST 10 THEN 3"
  , "        IF years AT LEAST 5 THEN 2"
  , "        OTHERWISE 1"
  , ""
  , "GIVEN years IS A NUMBER"
  , "      `guest pass` IS A BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`may use the archive` MEANS"
  , "    CONSIDER `the membership tier for` years"
  , "        WHEN 3 THEN TRUE"
  , "        WHEN 2 THEN `guest pass`"
  , "        OTHERWISE FALSE"
  ]

-- | A ladder as indented lines: a box (OPEN when drawn open, what it opens to
-- below it), AND, OR, NOT, a CONSIDER and its arms (a BRANCH, for IF).
outline :: V.IRExpr -> [T.Text]
outline = go 0
  where
    line d t = T.replicate (2 * d) " " <> t
    go :: Int -> V.IRExpr -> [T.Text]
    go d = \ case
      V.And _ xs -> line d "AND" : concatMap (go (d + 1)) xs
      V.Or _ xs -> line d "OR" : concatMap (go (d + 1)) xs
      V.Not _ x -> line d "NOT" : go (d + 1) x
      V.UBoolVar _ n _ _ _ x _ -> box d n.label x
      V.App _ n _ _ x -> box d n.label x
      V.TrueE _ _ -> [line d "TRUE"]
      V.FalseE _ _ -> [line d "FALSE"]
      V.InertE _ t _ -> [line d t]
      V.Consider _ scrutinee arms _ ->
        line d (if T.null scrutinee then "BRANCH" else "CONSIDER " <> scrutinee) : concatMap (arm (d + 1)) arms
    box d label = \ case
      Nothing -> [line d ("[" <> label <> "]")]
      Just x -> line d ("[" <> label <> "] OPEN") : go (d + 2) x
    arm d a = case a.guard of
      V.PatternGuard p -> line d ("WHEN " <> p) : go (d + 1) a.body
      V.OtherwiseGuard k -> line d k : go (d + 1) a.body
      V.ConditionGuard c -> line d "IF" : go (d + 1) c <> [line d "THEN"] <> go (d + 1) a.body

-- | What a ladder asks about, without its ids: a box, or a call drawn open and
-- what it opens to.
data Drawn = Asked T.Text | Opened T.Text [Drawn]
  deriving stock (Eq, Show)

drawn :: V.IRExpr -> [Drawn]
drawn = \ case
  V.And _ xs -> concatMap drawn xs
  V.Or _ xs -> concatMap drawn xs
  V.Not _ x -> drawn x
  V.UBoolVar _ n _ _ _ x _ -> [call n x]
  V.App _ n xs _ x -> call n x : concatMap drawn xs
  V.Consider _ _ arms _ -> concat [ (case a.guard of V.ConditionGuard c -> drawn c; _ -> []) <> drawn a.body | a <- arms ]
  _ -> []
  where
    call n = maybe (Asked n.label) (Opened n.label . drawn)

-- | How many nodes the calls drawn open add, the calls inside them included.
inCalls :: V.IRExpr -> Int
inCalls = go False
  where
    go inside e = fromEnum inside + sum (map (go inside) (kids e)) + maybe 0 (go True) (expansion e)
    expansion = \ case
      V.UBoolVar _ _ _ _ _ x _ -> x
      V.App _ _ _ _ x -> x
      _ -> Nothing
    kids = \ case
      V.And _ xs -> xs
      V.Or _ xs -> xs
      V.Not _ x -> [x]
      V.App _ _ xs _ _ -> xs
      V.Consider _ _ arms _ -> concat [ [c | V.ConditionGuard c <- [a.guard]] <> [a.body] | a <- arms ]
      _ -> []

tshow :: Show a => a -> T.Text
tshow = T.pack . show

-- | Every box and opened call, the ones inside opened calls included.
everything :: [Drawn] -> [Drawn]
everything = concatMap \ case
  d@(Opened _ inner) -> d : everything inner
  d -> [d]

-- | The atomId of every box a ladder asks about, inside opened calls too.
atomIds :: V.IRExpr -> [T.Text]
atomIds = \ case
  V.And _ xs -> concatMap atomIds xs
  V.Or _ xs -> concatMap atomIds xs
  V.Not _ x -> atomIds x
  V.UBoolVar _ _ _ _ aid x _ -> aid : maybe [] atomIds x
  V.App _ _ xs aid x -> aid : maybe [] atomIds x <> concatMap atomIds xs
  V.Consider _ _ arms _ -> concat [ (case a.guard of V.ConditionGuard c -> atomIds c; _ -> []) <> atomIds a.body | a <- arms ]
  _ -> []

-- | The language server's editor ladder (as the code lens draws it) and the
-- browser's ('Core.editorLadderByName').
editorLadders :: VersionedTextDocumentIdentifier -> TypeCheckResult -> [T.Text -> Either T.Text V.FunDecl]
editorLadders ver tc =
  [ \ name -> case ruleNamed tc name of
      Nothing -> Left ("no rule " <> name)
      Just d -> either (Left . Ladder.prettyPrintVizError) (Right . (.funDecl) . fst)
        (Ladder.doVisualize d (vizConfigOf ver tc False))
  , \ name -> either (Left . Core.prettyPrintVizError) (Right . (.funDecl) . fst)
      (Core.editorLadderByName (Core.importedCallees (importsOf tc)) (missingCasesFrom tc.infos) (toNormalizedUri ver._uri) "" 0 tc.module' tc.substitution False name)
  ]

-- | The language server's editor drawing of a rule, and what it recorded.
editorDrawing :: VersionedTextDocumentIdentifier -> TypeCheckResult -> T.Text -> IO (V.RenderAsLadderInfo, Ladder.VizState)
editorDrawing ver tc name = do
  d <- maybe (fail ("no rule " <> T.unpack name)) pure (ruleNamed tc name)
  either (fail . T.unpack . Ladder.prettyPrintVizError) pure (Ladder.doVisualize d (vizConfigOf ver tc False))

-- | Each call drawn open, the ones inside opened calls included: its box's id
-- and the call as written.
openedBoxes :: V.IRExpr -> [(Int, T.Text)]
openedBoxes = \ case
  V.And _ xs -> concatMap openedBoxes xs
  V.Or _ xs -> concatMap openedBoxes xs
  V.Not _ x -> openedBoxes x
  V.UBoolVar i n _ _ _ x _ -> opened i n x
  V.App i n xs _ x -> opened i n x <> concatMap openedBoxes xs
  V.Consider _ _ arms _ -> concat [ (case a.guard of V.ConditionGuard c -> openedBoxes c; _ -> []) <> openedBoxes a.body | a <- arms ]
  _ -> []
  where
    opened i n = maybe [] \ x -> (i.id, n.label) : openedBoxes x

ruleNamed :: TypeCheckResult -> T.Text -> Maybe (Decide Resolved)
ruleNamed tc name = case [ d | d <- topDecides, nameOf d == name ] of
  [d] -> Just d
  _ -> Nothing
  where
    MkModule _ _ section = tc.module'
    topDecides = go section
    go (MkSection _ _ _ decls) = concatMap top decls
    top = \ case
      Decide _ d -> [d]
      Section _ s -> go s
      _ -> []

nameOf :: Decide Resolved -> T.Text
nameOf (MkDecide _ _ (MkAppForm _ n _ _) _) =
  let t = rawNameToText (rawName (getActual n))
  in if T.any (== ' ') t then "`" <> t <> "`" else t
