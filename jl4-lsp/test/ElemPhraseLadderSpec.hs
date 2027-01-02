{-# LANGUAGE DataKinds, ExplicitNamespaces, OverloadedRecordDot, TupleSections #-}
-- | A call of the prelude's @elem@ is drawn as one box that says what it asks as a
-- phrase: the member, "is one of", and the list or its items. The wire carries
-- the phrase as a note on the call's box (@phrase@), which is still the call,
-- with the call's label and atom. Both editor ladders (the language server's
-- and the browser's) carry it alike. The service's ladder does not: it has the
-- call as it prints.
module ElemPhraseLadderSpec (spec) where

import Control.Exception (evaluate)
import Control.Monad.Except (runExceptT)
import Control.Monad.State (State, get, put, runState)
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KeyMap
import Data.ByteString.Lazy (toStrict)
import Data.Foldable (for_)
import Data.Maybe (fromMaybe)
import qualified Data.Text as T
import qualified Data.Text.Encoding as T
import qualified Data.Text.IO as T
import Data.Traversable (for)
import System.Timeout (timeout)
import Language.LSP.Protocol.Message (Method (..), TResponseError (..))
import Language.LSP.Protocol.Types
  ( CodeLens (..), Command (..), Diagnostic (..), DiagnosticSeverity (..), Null (..), VersionedTextDocumentIdentifier (..), type (|?) (..)
  , fromNormalizedUri, getUri, toNormalizedUri, uriToFilePath )

import L4.API (l4VisualizeByName)
import L4.API.EmbeddedLibraries (lookupEmbeddedLibrary)
import L4.Decision.QueryPlan (QueryPlanResponse (..), QueryRefusal (..))
import L4.Syntax (AppForm (..), Decide (..), Module (..), Resolved, Section (..), TopDecl (..), foldTopLevelDecides, getActual, getUnique, rawName, rawNameToText, Unique (..))
import qualified L4.Viz.Ladder as Core
import qualified L4.Viz.VizExpr as V

import CheckSource (checkSource)
import ImportOnceSpec (Mode (..), runTree)
import LSP.Core.Shake (RecentlyVisualised (..))
import LSP.Core.Types.Diagnostics (FileDiagnostic (..))
import LSP.L4.Actions (decisionGraphCodeLenses, decodeVisualiseArgs, queryPlanForRecent, visualise)
import LSP.L4.Rules (TypeCheckResult (..))
import qualified LSP.L4.Viz.Ladder as Ladder

import Test.Hspec

spec :: Spec
spec = describe "a call of the prelude's elem" $ do
  it "written out in the call has its items and no list" $
    for_ [("k1-written-out", kWrittenOut), ("long-member", kLongMember)] \ (stem, source) -> do
      phrases <- phrasesOf stem source
      for_ phrases \ (_, p) -> do
        p.list `shouldBe` Nothing
        p.items `shouldBe` Just ["Singapore", "Malaysia", "Brunei"]
        p.words `shouldBe` "is one of"

  it "reads its member as written" $ do
    phrases <- phrasesOf "k1-written-out" kWrittenOut
    for_ phrases \ (_, p) -> p.member `shouldBe` "applicant's nationality"

  it "keeps a first argument of many lines as one line" $ do
    phrases <- phrasesOf "long-member" kLongMember
    for_ phrases \ (_, p) -> do
      T.any (== '\n') p.member `shouldBe` False
      p.member `shouldBe` "IF applicant's `holds a return ticket` THEN applicant's nationality ELSE Japan"

  it "named, and defined as a list written out, has the name and its items" $ do
    phrases <- phrasesOf "k2-named-list" kNamedList
    for_ phrases \ (_, p) -> do
      p.member `shouldBe` "applicant's nationality"
      p.list `shouldBe` Just "`ASEAN founders`"
      p.items `shouldBe` Just ["Indonesia", "Malaysia", "Singapore", "Thailand", "Vietnam"]

  it "of an input has the list as written and no items" $ do
    phrases <- phrasesOf "k3-input-list" kInputList
    for_ phrases \ (_, p) -> do
      p.member `shouldBe` "\"smuggling\""
      p.list `shouldBe` Just "applicant's `listed offences`"
      p.items `shouldBe` Nothing

  it "is one box with the label and the atom it had, and is not drawn open" $ do
    atoms <- fmap concat $ for elemFixtures \ (stem, source, label, _) -> do
      (ver, tc) <- checkSource ("elem-" <> stem) source
      for (editorLadders ver tc) \ ladder -> do
        f <- either (fail . T.unpack) pure (ladder rule)
        case [ l | l@(V.UBoolVar _ _ _ _ _ _ _ (Just _)) <- leavesIn f.body ] of
          [V.UBoolVar _ n _ _ aid _ expansion _] -> do
            n.label `shouldBe` label
            expansion `shouldBe` Nothing
            pure (stem, aid)
          other -> expectationFailure ("expected one box with a phrase, got " <> show (length other)) >> pure (stem, "")
    -- the atom the call had before the note (the same in both ladders): a UUIDv5
    -- of the decision's name and the call's term key, which this change does not
    -- touch
    atoms `shouldBe` concat [ [(stem, atom), (stem, atom)] | (stem, _, _, atom) <- elemFixtures ]

  it "of a set (the prelude's is in) has the set as written and no items, with the same words" $ do
    phrases <- phrasesOf "set-member" kSetMember
    length phrases `shouldBe` 2
    for_ phrases \ (_, p) -> do
      p.member `shouldBe` "applicant's nationality"
      p.words `shouldBe` "is one of"
      p.list `shouldBe` Just "setFromList (LIST Singapore, Malaysia)"
      p.items `shouldBe` Nothing

  it "is the same in both editor ladders" $
    for_ fixtures \ (name, source) -> do
      phrases <- phrasesOf name source
      length phrases `shouldBe` 2
      map snd (take 1 phrases) `shouldBe` map snd (drop 1 phrases)

  it "is the same in the web editor, which checks the file and the prelude itself" $
    for_ fixtures \ (name, source) -> do
      phrases <- phrasesOf name source
      let wire = l4VisualizeByName source ("file:///" <> T.pack name <> ".l4") 1 rule False
      info <- either fail pure (Aeson.eitherDecodeStrict (T.encodeUtf8 wire)) :: IO V.RenderAsLadderInfo
      [ p | V.UBoolVar _ _ _ _ _ _ _ (Just p) <- leavesIn info.funDecl.body ] `shouldBe` map snd (take 1 phrases)

  it "is not in the service's ladder, which has the call as it prints" $
    for_ elemFixtures \ (stem, source, label, _) -> do
      (ver, tc) <- checkSource ("elem-" <> stem) source
      d <- maybe (fail "no rule") pure (ruleNamed tc rule)
      (info, _) <- either (fail . T.unpack . Ladder.prettyPrintVizError) pure
        (Ladder.doVisualize d (Ladder.mkVizConfig ver tc.module' tc.substitution False))
      [ (n.label, p) | V.UBoolVar _ n _ _ _ _ _ p <- leavesIn info.funDecl.body, "elem" `T.isPrefixOf` n.label ] `shouldBe` [(label, Nothing)]

  it "says a named list of thousands of items without reading the type of each" $ do
    let names = [ "\"name " <> T.pack (show i) <> "\"" | i <- [1 .. 12000 :: Int] ]
    (ver, tc) <- checkSource "elem-long-list" (kLongList names)
    for_ (editorLadders ver tc) \ ladder -> do
      said <- timeout 1000000 $ do
        f <- either (fail . T.unpack) pure (ladder "r")
        let items = concat [ fromMaybe [] p.items | V.UBoolVar _ _ _ _ _ _ _ (Just p) <- leavesIn f.body ]
        evaluate (if items == names then Right () else Left (length items))
      said `shouldBe` Just (Right ())

  it "keeps a field of the call's own input as written, in a call drawn open" $ do
    phrases <- phrasesIn "r" True "in-call-field" kFieldOfInput
    length phrases `shouldBe` 1
    for_ phrases \ (_, p) -> do
      p.member `shouldBe` "applicant's nationality"
      p.items `shouldBe` Just ["\"SG\"", "\"MY\""]

  it "puts the caller's name in the rule's own operation, in a call drawn open" $ do
    phrases <- phrasesIn "r" True "in-call-plain-name" kPlainName
    [ (which, p.member, p.list) | (which, p) <- phrases ] `shouldBe`
      [ (which, member, Just "`winning tickets`")
      | which <- ["language server"], member <- ["`the ticket` PLUS 1", "5 PLUS 1"] ]

  it "leaves a block comment out of what it says" $ do
    phrases <- phrasesIn "r" False "block-comment" kBlockComment
    length phrases `shouldBe` 2
    for_ phrases \ (_, p) -> do
      p.member `shouldBe` "n"
      p.items `shouldBe` Just ["1", "2", "3"]

  for_ commentForms \ (form, stem, source) ->
    it ("leaves a " <> form <> " out of an item of two lines, and out of the one that follows") $ do
      phrases <- phrasesIn "r" False stem source
      length phrases `shouldBe` 2
      for_ phrases \ (_, p) -> do
        p.member `shouldBe` "n"
        -- as the printer says the items: nothing of the comment, and not an item
        -- joined onto one line with half of it commented out
        p.items `shouldBe` Just ["1", "n PLUS 2", "3"]

  it "leaves a comment out of a member of two lines" $ do
    phrases <- phrasesIn "r" False "slash-comment-member" kSlashCommentMember
    length phrases `shouldBe` 2
    for_ phrases \ (_, p) -> do
      p.member `shouldBe` "n PLUS 1"
      p.items `shouldBe` Just ["1", "2"]

  it "says a string with two slashes in it as it is written" $ do
    phrases <- phrasesIn "r" False "url-string" kUrlString
    length phrases `shouldBe` 2
    for_ phrases \ (_, p) -> do
      p.member `shouldBe` "s"
      p.items `shouldBe` Just ["\"http://x\"", "\"b\""]

  it "leaves an annotation out of what it says" $ do
    phrases <- phrasesIn "r" False "description" kDescription
    length phrases `shouldBe` 2
    for_ phrases \ (_, p) -> do
      p.list `shouldBe` Just "base"
      p.items `shouldBe` Just ["\"a\"", "\"b\""]

  it "leaves a ditto out of what it says" $ do
    phrases <- phrasesIn "r" False "ditto" kDitto
    length phrases `shouldBe` 4
    -- a ditto stands for the tokens above it: it reads as the expression it makes, printed
    [ (p.member, p.items) | (which, p) <- phrases, which == "language server" ] `shouldBe`
      [ ("t's a", Just ["1", "2"]), ("t", Just ["3", "4"]) ]
    [ (p.member, p.items) | (which, p) <- phrases, which == "browser" ] `shouldBe`
      [ ("t's a", Just ["1", "2"]), ("t", Just ["3", "4"]) ]

  it "says a worked-out list, in a call drawn open, in the caller's names, as it prints" $ do
    phrases <- phrasesIn "r" True "worked-out" kWorkedOut
    length phrases `shouldBe` 1
    for_ phrases \ (_, p) -> do
      p.member `shouldBe` "a"
      p.items `shouldBe` Nothing
      -- the rule's own name for the cutoff is gone from it, and the caller's is in
      fmap (T.isInfixOf "AT LEAST cutoff") p.list `shouldBe` Just True
      fmap (T.isInfixOf "all1") p.list `shouldBe` Just True

  it "says the words of the prelude's own @nlg on elem" $ do
    (ver, tc) <- checkSource "elem-k1-written-out" kWrittenOut
    template <- elemTemplate tc
    -- the template is %x% <words> %list%: the placeholders x and list in that
    -- order, and nothing before, between or after them but the words
    case T.splitOn "%" template of
      ["", "x", between, "list", ""] -> for_ (editorLadders ver tc) \ ladder -> do
        f <- either (fail . T.unpack) pure (ladder rule)
        [ p.words | V.UBoolVar _ _ _ _ _ _ _ (Just p) <- leavesIn f.body ] `shouldBe` [T.strip between]
      _ -> expectationFailure ("the @nlg of elem is no longer %x% <words> %list%: " <> T.unpack template)

  it "is not read as a phrase when it is a rule of the user's own called elem" $ do
    (ver, tc) <- checkSource "elem-own" kOwnElem
    for_ (editorLadders ver tc) \ ladder -> do
      f <- either (fail . T.unpack) pure (ladder rule)
      [ () | V.UBoolVar _ _ _ _ _ _ _ (Just _) <- leavesIn f.body ] `shouldBe` []
    -- and the call is drawn open, as a rule of the file is, when the editor draws calls open
    f <- either (fail . T.unpack) pure (openLadder ver tc rule)
    [ () | V.UBoolVar _ _ _ _ _ _ (Just _) _ <- leavesIn f.body ] `shouldNotBe` []

  it "round-trips through JSON, and a wire without phrase still parses" $
    for_ fixtures \ (name, source) -> do
      (ver, tc) <- checkSource ("elem-" <> name) source
      [ladder, _] <- pure (editorLadders ver tc)
      f <- either (fail . T.unpack) pure (ladder rule)
      let wire = Aeson.encode f
      Aeson.eitherDecode wire `shouldBe` Right f
      -- one box has the key; no other box says "phrase": null
      T.count "\"phrase\"" (T.decodeUtf8 (toStrict wire)) `shouldBe` 1
      let old = Aeson.encode (withoutPhrase (either error id (Aeson.eitherDecode wire)))
      case Aeson.eitherDecode old :: Either String V.FunDecl of
        Left err -> expectationFailure err
        Right g -> [ () | V.UBoolVar _ _ _ _ _ _ _ (Just _) <- leavesIn g.body ] `shouldBe` []

  -- The editor's drawing and its plan have what the check found, also after a refresh
  -- from a newer check (legalese/l4-ide#1641).
  it "a case that a CONSIDER misses is a box that is not a question, and the plan settles nothing there" $ do
    let noBoat = "L4 has no answer for this case: boat"
        planAt store = [ (p.determined, fmap (.reasons) p.refusal)
                       | Just r <- [store], let p = queryPlanForRecent r "homely" [("k EQUALS house", False), ("k EQUALS flat", False)] ]
    (ver, tc) <- checkSource "missing-case-editor" kMissingCase
    args <- lensArgsFor "homely" tc ver
    (drawn, store) <- request tc ver args Nothing
    fmap (refusalsOf . (.funDecl)) drawn `shouldBe` Just [(noBoat, noBoat)]
    planAt store `shouldBe` [(Nothing, Just [noBoat])]
    (again, store') <- request tc ver [] store
    fmap (refusalsOf . (.funDecl)) again `shouldBe` Just [(noBoat, noBoat)]
    planAt store' `shouldBe` [(Nothing, Just [noBoat])]

  describe "a name from an imported file that always refuses" $ do
    let refusing = [("TBD", "TBD: this rule has not been written yet"), ("`not our case`", "TBD: this rule has not been written yet")]

    it "is marked in the editor's ladder as a box that is not a question, and still is after a refresh" $ do
      (ver, tc) <- checkTree "refusing-import" kRefusingImport
      args <- lensArgsFor "payable" tc ver
      (drawn, store) <- request tc ver args Nothing
      fmap (refusalsOf . (.funDecl)) drawn `shouldBe` Just refusing
      (again, _) <- request tc ver [] store
      fmap (refusalsOf . (.funDecl)) again `shouldBe` Just refusing

    -- `l4 coverage` draws with such a config, and the web editor with its own module
    -- only.
    it "is not marked where the caller gave no imports" $ do
      (ver, tc) <- checkTree "refusing-import-plain" kRefusingImport
      for_ (editorLadders ver tc) \ ladder -> do
        f <- either (fail . T.unpack) pure (ladder "payable")
        refusalsOf f `shouldBe` []

  describe "a list named from an imported file" $ do
    it "has its items and its name, as a list of the same file has" $ do
      (ver, tc) <- checkTree "elem-imported-list" (treeOf fiveFounders kImportedList)
      ps <- editorPhrases rule ver tc
      same <- phrasesOf "k2-named-list" kNamedList
      ps `shouldBe` take 1 (map snd same)
      [ (p.list, p.items) | p <- ps ] `shouldBe` [(Just "`ASEAN founders`", Just ["Indonesia", "Malaysia", "Singapore", "Thailand", "Vietnam"])]

    it "is one box in the browser's ladder, which draws one module" $ do
      (ver, tc) <- checkTree "elem-imported-list-browser" (treeOf fiveFounders kImportedList)
      f <- either (fail . T.unpack) pure ((editorLadders ver tc !! 1) rule)
      [ (p.list, p.items) | V.UBoolVar _ _ _ _ _ _ _ (Just p) <- leavesIn f.body ] `shouldBe` [(Just "`ASEAN founders`", Nothing)]

    it "has the items of the definition the rule reads, not of one of the same spelling" $ do
      -- the file defines `ASEAN founders` again, as a list of strings, and the
      -- type of the rule's other argument says which of the two each rule reads
      (ver, tc) <- checkTree "elem-two-definitions" (treeOf fiveFounders kTwoDefinitions)
      -- the two definitions have one key between them (each is the first rule of
      -- its file), so a lookup by key alone could not tell them apart either
      let (importedKeys, localKeys) = founderKeys tc
      importedKeys `shouldBe` localKeys
      length localKeys `shouldBe` 1
      imported <- editorPhrases rule ver tc
      local <- editorPhrases "`is a listed name`" ver tc
      [ (p.list, p.items) | p <- imported ] `shouldBe` [(Just "`ASEAN founders`", Just ["Indonesia", "Malaysia", "Singapore", "Thailand", "Vietnam"])]
      [ (p.list, p.items) | p <- local ] `shouldBe` [(Just "`ASEAN founders`", Just ["\"Brunei\"", "\"Japan\""])]

    it "is one box with its name when the imported name is not a list written out" $ do
      (ver, tc) <- checkTree "elem-imported-filter" (treeOf fiveFounders kImportedFilter)
      ps <- editorPhrases rule ver tc
      [ (p.list, p.items) | p <- ps ] `shouldBe` [(Just "`ASEAN without Thailand`", Nothing)]

    it "is read again from the newer check when the ladder is refreshed" $ do
      -- two checks of the same entry, whose import lists different items: the
      -- refresh must draw the newer check's, so it takes the newer check's imports
      (verA, tcA) <- checkTree "elem-refresh-older" (treeOf fiveFounders kImportedList)
      (verB, tcB) <- checkTree "elem-refresh-newer" (treeOf "Brunei, Japan" kImportedList)
      args <- lensArgsFor rule tcA verA
      (Just first, store) <- request tcA verA args Nothing
      itemsIn first `shouldBe` [Just ["Indonesia", "Malaysia", "Singapore", "Thailand", "Vietnam"]]
      (Just refreshed, _) <- request tcB verB [] store
      itemsIn refreshed `shouldBe` [Just ["Brunei", "Japan"]]

-- | The template of the @\@nlg@ on the prelude's @elem@, as the prelude the
-- check imported has it: its file when it came from one (@JL4_LIBRARY_PATH@, or
-- beside the importer), the embedded library otherwise.
elemTemplate :: TypeCheckResult -> IO T.Text
elemTemplate tc = do
  source <- case [ uri | d <- tc.dependencies, let MkModule _ uri _ = d.module', "/prelude.l4" `T.isSuffixOf` (fromNormalizedUri uri).getUri ] of
    [uri] -> case uriToFilePath (fromNormalizedUri uri) of
      Just file -> T.readFile file
      Nothing -> maybe (fail "no embedded prelude") pure (lookupEmbeddedLibrary "prelude")
    uris -> fail ("expected the prelude among the imports once, found " <> show (length uris))
  case [ T.strip template | line <- T.lines source, Just call <- [T.stripPrefix "elem " line], Just template <- [T.stripPrefix "@nlg " (snd (T.breakOn "@nlg " call))] ] of
    [template] -> pure template
    templates -> fail ("expected one @nlg on elem in the prelude, found " <> show (length templates))

rule :: T.Text
rule = "`may enter without a visa`"

-- | Each fixture, its name and source, the label of its call of elem (the call
-- as the drawing printed it before the phrase), and the atom id that call had
-- before the note, read off the drawing without it.
elemFixtures :: [(String, T.Text, T.Text, T.Text)]
elemFixtures =
  [ ("k1-written-out", kWrittenOut, "elem OF (applicant's nationality), (LIST Singapore, Malaysia, Brunei)", "5acc1261-cae4-5d32-a297-bcc9833dcc5b")
  , ("k2-named-list", kNamedList, "elem OF (applicant's nationality), `ASEAN founders`", "85f99d88-ecb5-5805-90d2-9ad84530b2a5")
  , ("k3-input-list", kInputList, "elem OF \"smuggling\", (applicant's `listed offences`)", "a11fe62d-5f20-5972-ac9e-f168218714f7")
  ]

fixtures :: [(String, T.Text)]
fixtures = [ (stem, source) | (stem, source, _, _) <- elemFixtures ]

-- | The phrase of each box that has one, in each editor ladder, with the
-- ladder's name: in the rule of the fixture that the may-enter rule is.
phrasesOf :: String -> T.Text -> IO [(String, V.MemberPhrase)]
phrasesOf = phrasesIn rule False

-- | 'phrasesOf', for the rule with this name, and only for the boxes inside a
-- call drawn open if asked.
phrasesIn :: T.Text -> Bool -> String -> T.Text -> IO [(String, V.MemberPhrase)]
phrasesIn name inCalls stem source = do
  (ver, tc) <- checkSource ("elem-" <> stem) source
  let ladders = if inCalls then [("language server", openLadder ver tc)] else zip ["language server", "browser"] (editorLadders ver tc)
  fmap concat $ for ladders \ (which, ladder) -> do
    f <- either (fail . T.unpack) pure (ladder name)
    let boxes = if inCalls then concat [ leavesIn x | V.UBoolVar _ _ _ _ _ _ (Just x) _ <- leavesIn f.body ] else leavesIn f.body
    case [ p | V.UBoolVar _ _ _ _ _ _ _ (Just p) <- boxes ] of
      [] -> expectationFailure (which <> " has no box with a phrase") >> pure []
      ps -> pure [ (which, p) | p <- ps ]

-- | The language server's editor ladder (as the code lens draws it) and the
-- browser's ('Core.visualizeByName'), each by the name of a rule.
editorLadders :: VersionedTextDocumentIdentifier -> TypeCheckResult -> [T.Text -> Either T.Text V.FunDecl]
editorLadders ver tc =
  [ \ name -> case ruleNamed tc name of
      Nothing -> Left ("no rule " <> name)
      Just d -> either (Left . Ladder.prettyPrintVizError) (Right . (.funDecl) . fst)
        (Ladder.doVisualize d (Ladder.withMemberPhrases (Ladder.mkVizConfig ver tc.module' tc.substitution False)))
  , \ name -> either (Left . Core.prettyPrintVizError) (Right . (.funDecl))
      (Core.visualizeByName (toNormalizedUri ver._uri) "" 0 tc.module' tc.substitution False name)
  ]

-- | The language server's ladder with the calls of the module's own rules drawn
-- open (the browser's does not draw them open).
openLadder :: VersionedTextDocumentIdentifier -> TypeCheckResult -> T.Text -> Either T.Text V.FunDecl
openLadder ver tc name = case ruleNamed tc name of
  Nothing -> Left ("no rule " <> name)
  Just d -> either (Left . Ladder.prettyPrintVizError) (Right . (.funDecl) . fst)
    (Ladder.doVisualize d (Ladder.withCallExpansions (Ladder.withMemberPhrases (Ladder.mkVizConfig ver tc.module' tc.substitution False))))

ruleNamed :: TypeCheckResult -> T.Text -> Maybe (Decide Resolved)
ruleNamed tc name = case [ d | d <- topDecides, nameOf d == name ] of
  [d] -> Just d
  _ -> Nothing
  where
    MkModule _ _ section = tc.module'
    topDecides = go section
    go (MkSection _ _ _ _ decls) = concatMap top decls
    top = \ case
      Decide _ d -> [d]
      Section _ s -> go s
      _ -> []

nameOf :: Decide Resolved -> T.Text
nameOf (MkDecide _ _ (MkAppForm _ n _ _) _) =
  let t = rawNameToText (rawName (getActual n))
  in if T.any (== ' ') t then "`" <> t <> "`" else t

-- | Every box of a ladder, the ones inside a call drawn open too.
leavesIn :: V.IRExpr -> [V.IRExpr]
leavesIn = \ case
  e@(V.UBoolVar _ _ _ _ _ _ x _) -> e : maybe [] leavesIn x
  V.And _ xs -> concatMap leavesIn xs
  V.Or _ xs -> concatMap leavesIn xs
  V.Not _ x -> leavesIn x
  V.App _ _ xs _ x -> concatMap leavesIn xs <> maybe [] leavesIn x
  V.Implies _ a b _ -> leavesIn a <> leavesIn b
  _ -> []

withoutPhrase :: Aeson.Value -> Aeson.Value
withoutPhrase = \ case
  Aeson.Object o -> Aeson.Object (KeyMap.map withoutPhrase (KeyMap.delete (Key.fromText "phrase") o))
  Aeson.Array a -> Aeson.Array (fmap withoutPhrase a)
  v -> v

-- | What the fixtures share: the prelude, the nationalities, and a traveller
-- (each rule reads some of the traveller's fields).
travellers :: [T.Text]
travellers =
  [ "IMPORT prelude"
  , ""
  , "DECLARE Nationality IS ONE OF"
  , "    Singapore"
  , "    Malaysia"
  , "    Brunei"
  , "    Indonesia"
  , "    Thailand"
  , "    Vietnam"
  , "    Japan"
  , ""
  , "DECLARE Traveller HAS"
  , "    nationality                 IS A Nationality"
  , "    `listed offences`           IS A LIST OF STRING"
  , "    `holds a return ticket`     IS A BOOLEAN"
  , "    `days of stay planned`      IS A NUMBER"
  , "    `holds a long-term pass`    IS A BOOLEAN"
  , "    `has a criminal record`     IS A BOOLEAN"
  , ""
  ]

kWrittenOut :: T.Text
kWrittenOut = T.unlines $ travellers <>
  [ "GIVEN applicant IS A Traveller"
  , "GIVETH A BOOLEAN"
  , "`may enter without a visa` applicant MEANS"
  , "        elem (applicant's nationality) (LIST Singapore, Malaysia, Brunei)"
  , "    AND applicant's `holds a return ticket`"
  , "    AND applicant's `days of stay planned` AT MOST 30"
  , "    AND NOT applicant's `has a criminal record`"
  ]

kNamedList :: T.Text
kNamedList = T.unlines $ travellers <>
  [ "GIVETH A LIST OF Nationality"
  , "DECIDE `ASEAN founders` IS LIST Indonesia, Malaysia, Singapore, Thailand, Vietnam"
  , ""
  , "GIVEN applicant IS A Traveller"
  , "GIVETH A BOOLEAN"
  , "`may enter without a visa` applicant MEANS"
  , "        (      elem (applicant's nationality) `ASEAN founders`"
  , "            OR applicant's `holds a long-term pass` )"
  , "    AND applicant's `holds a return ticket`"
  , "    AND applicant's `days of stay planned` AT MOST 30"
  ]

kSetMember :: T.Text
kSetMember = T.unlines $ travellers <>
  [ "GIVEN applicant IS A Traveller"
  , "GIVETH A BOOLEAN"
  , "`may enter without a visa` applicant MEANS"
  , "        applicant's nationality `is in` (setFromList (LIST Singapore, Malaysia))"
  , "    AND applicant's `holds a long-term pass`"
  ]

kInputList :: T.Text
kInputList = T.unlines $ travellers <>
  [ "GIVEN applicant IS A Traveller"
  , "GIVETH A BOOLEAN"
  , "`may enter without a visa` applicant MEANS"
  , "        NOT elem \"smuggling\" (applicant's `listed offences`)"
  , "    AND (      applicant's `holds a long-term pass`"
  , "            OR (     applicant's `holds a return ticket`"
  , "                 AND applicant's `days of stay planned` AT MOST 30 ) )"
  ]

kLongMember :: T.Text
kLongMember = T.unlines $ travellers <>
  [ "GIVEN applicant IS A Traveller"
  , "GIVETH A BOOLEAN"
  , "`may enter without a visa` applicant MEANS"
  , "        elem (IF applicant's `holds a return ticket`"
  , "                THEN applicant's nationality"
  , "                ELSE Japan)"
  , "             (LIST Singapore, Malaysia, Brunei)"
  , "    AND applicant's `holds a return ticket`"
  , "    AND applicant's `days of stay planned` AT MOST 30"
  , "    AND NOT applicant's `has a criminal record`"
  ]


kOwnElem :: T.Text
kOwnElem = T.unlines
  [ "DECLARE Nationality IS ONE OF"
  , "    Singapore"
  , "    Malaysia"
  , "    Brunei"
  , ""
  , "DECLARE Traveller HAS"
  , "    nationality IS A Nationality"
  , ""
  , "GIVEN x IS A Nationality"
  , "      list IS A LIST OF Nationality"
  , "GIVETH A BOOLEAN"
  , "elem x list MEANS"
  , "    CONSIDER list"
  , "        WHEN EMPTY THEN FALSE"
  , "        WHEN y FOLLOWED BY ys THEN x EQUALS y OR elem x ys"
  , ""
  , "GIVEN applicant IS A Traveller"
  , "GIVETH A BOOLEAN"
  , "`may enter without a visa` applicant MEANS"
  , "    elem (applicant's nationality) (LIST Singapore, Malaysia, Brunei)"
  ]

kFieldOfInput :: T.Text
kFieldOfInput = T.unlines
  [ "IMPORT prelude"
  , ""
  , "DECLARE P HAS"
  , "    nationality IS A STRING"
  , ""
  , "GIVEN p IS A P"
  , "GIVETH A BOOLEAN"
  , "`from a listed place` p MEANS elem (p's nationality) (LIST \"SG\", \"MY\")"
  , ""
  , "GIVEN applicant IS A P"
  , "GIVETH A BOOLEAN"
  , "r applicant MEANS `from a listed place` applicant"
  ]

kPlainName :: T.Text
kPlainName = T.unlines
  [ "IMPORT prelude"
  , ""
  , "GIVEN n IS A NUMBER"
  , "      ok IS A LIST OF NUMBER"
  , "GIVETH A BOOLEAN"
  , "`next is allowed` n ok MEANS elem (n PLUS 1) ok"
  , ""
  , "GIVEN `the ticket` IS A NUMBER"
  , "      `winning tickets` IS A LIST OF NUMBER"
  , "GIVETH A BOOLEAN"
  , "r `the ticket` `winning tickets` MEANS"
  , "        `next is allowed` `the ticket` `winning tickets`"
  , "    AND `next is allowed` 5 `winning tickets`"
  ]

-- | A name looked up in a list of these, written out by another rule.
kLongList :: [T.Text] -> T.Text
kLongList names = T.unlines
  [ "IMPORT prelude"
  , ""
  , "GIVETH A LIST OF STRING"
  , "DECIDE `the names` IS LIST"
  , T.intercalate ",\n" (map ("    " <>) names)
  , ""
  , "GIVEN n IS A STRING"
  , "GIVETH A BOOLEAN"
  , "r n MEANS elem n `the names`"
  ]

kBlockComment :: T.Text
kBlockComment = T.unlines
  [ "IMPORT prelude"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A BOOLEAN"
  , "r n MEANS"
  , "  elem n {- the number -} (LIST 1 {- one -}, {- two -} 2, 3)"
  ]

kDescription :: T.Text
kDescription = T.unlines
  [ "IMPORT prelude"
  , ""
  , "GIVETH A LIST OF STRING"
  , "DECIDE base IS LIST \"a\" @desc first"
  , "                  , \"b\""
  , ""
  , "GIVEN n IS A STRING"
  , "GIVETH A BOOLEAN"
  , "r n MEANS elem n base"
  ]

kDitto :: T.Text
kDitto = T.unlines
  [ "IMPORT prelude"
  , ""
  , "DECLARE T HAS"
  , "  a IS A NUMBER"
  , ""
  , "GIVEN t IS A T"
  , "GIVETH A BOOLEAN"
  , "r t MEANS"
  , "     elem (t's a) (LIST 1, 2)"
  , "  OR ^    ^^  ^ ^ ^^    3, 4)"
  ]

-- | A list whose second item is of two lines with a comment in it, and whose
-- first has one after it, in each form the lexer reads: @//@ and @--@ to the end
-- of the line, @{- -}@ and @/* */@ round some lines. Each is named by its form,
-- and by the stem of its file.
commentForms :: [(String, String, T.Text)]
commentForms =
  [ ("// comment", "slash-comment", comment "// the first" "// the second" "// the third")
  , ("-- comment", "dash-comment", comment "-- the first" "-- the second" "-- the third")
  , ("{- -} comment", "brace-comment", comment "{- the first -}" "{- the second\n                 line -}" "{- the third -}")
  , ("/* */ comment", "star-comment", comment "/* the first */" "/* the second\n                 line */" "/* the third */")
  ]
  where
    comment first second third = T.unlines
      [ "IMPORT prelude"
      , ""
      , "GIVEN n IS A NUMBER"
      , "GIVETH A BOOLEAN"
      , "r n MEANS"
      , "  elem n (LIST 1, " <> first
      , "              (n PLUS " <> second
      , "                 2), " <> third
      , "              3)"
      ]

kSlashCommentMember :: T.Text
kSlashCommentMember = T.unlines
  [ "IMPORT prelude"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A BOOLEAN"
  , "r n MEANS"
  , "  elem (n // the member"
  , "          PLUS 1) (LIST 1, 2)"
  ]

kUrlString :: T.Text
kUrlString = T.unlines
  [ "IMPORT prelude"
  , ""
  , "GIVEN s IS A STRING"
  , "GIVETH A BOOLEAN"
  , "r s MEANS elem s (LIST \"http://x\", \"b\")"
  ]

kWorkedOut :: T.Text
kWorkedOut = T.unlines
  [ "IMPORT prelude"
  , ""
  , "GIVEN n IS A NUMBER"
  , "      lo IS A NUMBER"
  , "      xs IS A LIST OF NUMBER"
  , "GIVETH A BOOLEAN"
  , "`in the high ones` n lo xs MEANS elem n (filter (GIVEN y YIELD y AT LEAST lo) xs)"
  , ""
  , "GIVEN a IS A NUMBER"
  , "      cutoff IS A NUMBER"
  , "      all1 IS A LIST OF NUMBER"
  , "GIVETH A BOOLEAN"
  , "r a cutoff all1 MEANS `in the high ones` a cutoff all1"
  ]

-- | Check an entry file called @entry.l4@ that imports the other files of the
-- fixture, which sit beside it, as the language server checks it.
checkTree :: String -> [(String, T.Text)] -> IO (VersionedTextDocumentIdentifier, TypeCheckResult)
checkTree label files = do
  (diags, mTc) <- runTree label Check files "entry"
  [ d.fdLspDiagnostic._message | d <- diags, d.fdLspDiagnostic._severity == Just DiagnosticSeverity_Error ] `shouldBe` []
  case mTc of
    Nothing -> fail ("fixture " <> label <> " did not type-check")
    Just tc -> let MkModule _ uri _ = tc.module' in pure (VersionedTextDocumentIdentifier (fromNormalizedUri uri) 0, tc)

type Store = Maybe RecentlyVisualised

-- | One @l4.visualize@ request, as the handler runs it ('visualise', with the
-- store of the last render held in 'State'): the config it draws with, the
-- imports of the check included, is the one the editor makes.
request :: TypeCheckResult -> VersionedTextDocumentIdentifier -> [Aeson.Value] -> Store -> IO (Maybe V.RenderAsLadderInfo, Store)
request tc verId args store = case decodeVisualiseArgs args of
  Left err -> fail ("decodeVisualiseArgs: " <> T.unpack err)
  Right msrcPos -> do
    let run :: State Store (Either (TResponseError 'Method_WorkspaceExecuteCommand) (Aeson.Value |? Null))
        run = runExceptT (visualise (Just tc) (get, put . Just) verId msrcPos)
    case runState run store of
      (Left e, _) -> fail ("visualise: " <> T.unpack e._message)
      (Right (InL v), store') -> case Aeson.fromJSON v of
        Aeson.Success info -> pure (Just info, store')
        Aeson.Error e -> fail ("the reply is no ladder: " <> e)
      (Right (InR Null), store') -> pure (Nothing, store')

-- | The arguments the "Decision graph" lens sends for the rule with this name,
-- minus the document id.
lensArgsFor :: T.Text -> TypeCheckResult -> VersionedTextDocumentIdentifier -> IO [Aeson.Value]
lensArgsFor wanted tc verId = do
  let lenses =
        [ args
        | CodeLens {_command = Just Command {_command = "l4.visualize", _arguments = Just (_ : args)}}
            <- decisionGraphCodeLenses verId tc
        ]
  named <- traverse (\ args -> (, args) . fmap (.funDecl.fnName.label) . fst <$> request tc verId args Nothing) lenses
  case [ args | (Just n, args) <- named, n == wanted ] of
    [args] -> pure args
    other -> fail ("expected one lens for " <> T.unpack wanted <> ", found " <> show (length other))

-- | The items of each box with a phrase, in a reply.
itemsIn :: V.RenderAsLadderInfo -> [Maybe [T.Text]]
itemsIn info = [ p.items | V.UBoolVar _ _ _ _ _ _ _ (Just p) <- leavesIn info.funDecl.body ]

-- | What the editor is told about the boxes that evaluation can only refuse at: the
-- label of each, and the reason.
refusalsOf :: V.FunDecl -> [(T.Text, T.Text)]
refusalsOf f = [ (n.label, r.reason) | r <- f.refusals, V.UBoolVar _ n _ _ _ _ _ _ <- leavesIn f.body, n.unique == r.unique ]

-- | The phrase of each box of the rule with this name, as the editor draws it
-- ('request'): the language server's ladder, as the handler configures it.
editorPhrases :: T.Text -> VersionedTextDocumentIdentifier -> TypeCheckResult -> IO [V.MemberPhrase]
editorPhrases name ver tc = do
  args <- lensArgsFor name tc ver
  request tc ver args Nothing >>= \ case
    (Just info, _) -> pure [ p | V.UBoolVar _ _ _ _ _ _ _ (Just p) <- leavesIn info.funDecl.body ]
    (Nothing, _) -> fail ("no ladder for " <> T.unpack name)

-- | The files the fixtures import, beside the entry file: the nationalities, and
-- the founders of ASEAN as a list written out and a list worked out from it.
treeOf :: T.Text -> T.Text -> [(String, T.Text)]
treeOf founders entry = [("nationtypes", nationTypes), ("nations", nationsOf founders), ("entry", entry)]

nationTypes :: T.Text
nationTypes = T.unlines
  [ "DECLARE Nationality IS ONE OF"
  , "    Singapore"
  , "    Malaysia"
  , "    Brunei"
  , "    Indonesia"
  , "    Thailand"
  , "    Vietnam"
  , "    Japan"
  ]

nationsOf :: T.Text -> T.Text
nationsOf founders = T.unlines
  [ "IMPORT prelude"
  , "IMPORT nationtypes"
  , ""
  , "GIVETH A LIST OF Nationality"
  , "DECIDE `ASEAN founders` IS LIST " <> founders
  , ""
  , "GIVETH A LIST OF Nationality"
  , "DECIDE `ASEAN without Thailand` IS filter (GIVEN n YIELD NOT (n EQUALS Thailand)) `ASEAN founders`"
  ]

fiveFounders :: T.Text
fiveFounders = "Indonesia, Malaysia, Singapore, Thailand, Vietnam"

-- | What the entry files share: the imports, and a traveller.
entryHeader :: [T.Text]
entryHeader =
  [ "IMPORT prelude"
  , "IMPORT nationtypes"
  , "IMPORT nations"
  , ""
  , "DECLARE Traveller HAS"
  , "    nationality                 IS A Nationality"
  , "    `holds a return ticket`     IS A BOOLEAN"
  , ""
  ]

-- | A rule that says nothing of a boat.
kMissingCase :: T.Text
kMissingCase = T.unlines
  [ "DECLARE Kind IS ONE OF house, flat, boat"
  , ""
  , "GIVEN k IS A Kind"
  , "      t IS A BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "DECIDE homely k t IF CONSIDER k WHEN house THEN TRUE, WHEN flat THEN t"
  ]

-- | A rule with the prelude's placeholder in it, and with a rule of an imported file
-- that names that placeholder.
kRefusingImport :: [(String, T.Text)]
kRefusingImport =
  [ ("cases", T.unlines
      [ "IMPORT prelude"
      , ""
      , "GIVETH A BOOLEAN"
      , "`not our case` MEANS TBD"
      ])
  , ("entry", T.unlines
      [ "IMPORT prelude"
      , "IMPORT cases"
      , ""
      , "GIVEN a IS A BOOLEAN"
      , "GIVETH A BOOLEAN"
      , "DECIDE payable IF a AND (TBD OR `not our case`)"
      ])
  ]

kImportedList :: T.Text
kImportedList = T.unlines $ entryHeader <>
  [ "GIVEN applicant IS A Traveller"
  , "GIVETH A BOOLEAN"
  , "`may enter without a visa` applicant MEANS"
  , "        elem (applicant's nationality) `ASEAN founders`"
  , "    AND applicant's `holds a return ticket`"
  ]

-- | The imported name, defined again here as a list of another type, the first
-- rule of the file as the imported one is of its file. The type of the other
-- argument of @elem@ says which of the two a call reads.
kTwoDefinitions :: T.Text
kTwoDefinitions = T.unlines
  [ "IMPORT prelude"
  , "IMPORT nationtypes"
  , "IMPORT nations"
  , ""
  , "GIVETH A LIST OF STRING"
  , "DECIDE `ASEAN founders` IS LIST \"Brunei\", \"Japan\""
  , ""
  , "GIVEN nationality IS A Nationality"
  , "GIVETH A BOOLEAN"
  , "`may enter without a visa` nationality MEANS elem nationality `ASEAN founders`"
  , ""
  , "GIVEN word IS A STRING"
  , "GIVETH A BOOLEAN"
  , "`is a listed name` word MEANS elem word `ASEAN founders`"
  ]

-- | The keys of the rules called @ASEAN founders@ that the check imports, and of
-- those it defines.
founderKeys :: TypeCheckResult -> ([Int], [Int])
founderKeys tc = (concat [ keyIn d.module' | d <- tc.dependencies, "/nations.l4" `T.isSuffixOf` (let MkModule _ u _ = d.module' in (fromNormalizedUri u).getUri) ], keyIn tc.module')
  where
    keyIn m = [ (getUnique n).unique | MkDecide _ _ (MkAppForm _ n _ _) _ <- foldTopLevelDecides (\ d -> [d]) m, rawNameToText (rawName (getActual n)) == "ASEAN founders" ]

kImportedFilter :: T.Text
kImportedFilter = T.unlines $ entryHeader <>
  [ "GIVEN applicant IS A Traveller"
  , "GIVETH A BOOLEAN"
  , "`may enter without a visa` applicant MEANS"
  , "        elem (applicant's nationality) `ASEAN without Thailand`"
  , "    AND applicant's `holds a return ticket`"
  ]
