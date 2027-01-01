{-# LANGUAGE OverloadedRecordDot #-}
-- | A call of the prelude's @elem@ is drawn as one box that says what it asks as a
-- phrase: the member, "is one of", and the list or its items. The wire carries
-- the phrase as a note on the call's box (@phrase@), which is still the call,
-- with the call's label and atom. Both editor ladders (the language server's
-- and the browser's) carry it alike. The service's ladder does not: the items
-- of a named list are in the body of another rule, which that ladder leaves
-- out.
module ElemPhraseLadderSpec (spec) where

import Control.Exception (evaluate)
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KeyMap
import Data.ByteString.Lazy (toStrict)
import Data.Foldable (for_)
import Data.Maybe (fromMaybe)
import qualified Data.Set as Set
import qualified Data.Text as T
import qualified Data.Text.Encoding as T
import qualified Data.Text.IO as T
import Data.Traversable (for)
import System.Timeout (timeout)
import Language.LSP.Protocol.Types (VersionedTextDocumentIdentifier (..), fromNormalizedUri, getUri, toNormalizedUri, uriToFilePath)

import L4.API (l4VisualizeByName)
import L4.API.EmbeddedLibraries (lookupEmbeddedLibrary)
import L4.Syntax (AppForm (..), Decide (..), Module (..), Unique (..), getUnique)
import qualified L4.Viz.Ladder as Core
import qualified L4.Viz.VizExpr as V

import CheckSource (checkSource)
import LSP.L4.Rules (TypeCheckResult (..))
import qualified LSP.L4.Viz.Ladder as Ladder
import OpenCallsLadderSpec (editorLadders, ruleNamed)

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

  it "is one box with the label and the atom it had, and is not drawn open" $
    for_ elemFixtures \ (stem, source, label, field, named) -> do
      (ver, tc) <- checkSource ("elem-" <> stem) source
      for_ (editorLadders ver tc) \ ladder -> do
        f <- either (fail . T.unpack) pure (ladder rule)
        case [ l | l@(V.UBoolVar _ _ _ _ _ _ (Just _)) <- leavesIn f.body ] of
          [V.UBoolVar _ n _ _ aid expansion _] -> do
            n.label `shouldBe` label
            expansion `shouldBe` Nothing
            [applicant] <- pure f.params
            roots <- for named \ r -> maybe (fail ("no rule " <> T.unpack r)) pure (ruleUnique tc r)
            aid `shouldBe` Core.generateAtomId f.fnName.label label
              (Set.fromList (Core.MkInputRef {rootUnique = applicant.unique, path = [field]} : [ Core.MkInputRef {rootUnique = u, path = []} | u <- roots ]))
          other -> expectationFailure ("expected one box with a phrase, got " <> show (length other))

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
      [ p | V.UBoolVar _ _ _ _ _ _ (Just p) <- leavesIn info.funDecl.body ] `shouldBe` map snd (take 1 phrases)

  it "is not in the service's ladder, which has the call as it prints" $
    for_ elemFixtures \ (stem, source, label, _, _) -> do
      (ver, tc) <- checkSource ("elem-" <> stem) source
      d <- maybe (fail "no rule") pure (ruleNamed tc rule)
      (info, _) <- either (fail . T.unpack . Ladder.prettyPrintVizError) pure
        (Ladder.doVisualize d (Ladder.mkVizConfig ver tc.module' tc.substitution False))
      core <- either (fail . T.unpack . Core.prettyPrintVizError) pure
        (Core.visualizeByName (toNormalizedUri ver._uri) "" 0 tc.module' tc.substitution False rule)
      for_ [info.funDecl, core.funDecl] \ f ->
        [ (n.label, p) | V.UBoolVar _ n _ _ _ _ p <- leavesIn f.body, "elem" `T.isPrefixOf` n.label ] `shouldBe` [(label, Nothing)]

  it "says a named list of thousands of items without reading the type of each" $ do
    let names = [ "\"name " <> T.pack (show i) <> "\"" | i <- [1 .. 12000 :: Int] ]
    (ver, tc) <- checkSource "elem-long-list" (kLongList names)
    for_ (editorLadders ver tc) \ ladder -> do
      said <- timeout 1000000 $ do
        f <- either (fail . T.unpack) pure (ladder "r")
        let items = concat [ fromMaybe [] p.items | V.UBoolVar _ _ _ _ _ _ (Just p) <- leavesIn f.body ]
        evaluate (if items == names then Right () else Left (length items))
      said `shouldBe` Just (Right ())

  it "keeps a field of the call's own input as written, in a call drawn open" $ do
    phrases <- phrasesIn "r" True "in-call-field" kFieldOfInput
    length phrases `shouldBe` 2
    for_ phrases \ (_, p) -> do
      p.member `shouldBe` "applicant's nationality"
      p.items `shouldBe` Just ["\"SG\"", "\"MY\""]

  it "puts the caller's name in the rule's own operation, in a call drawn open" $ do
    phrases <- phrasesIn "r" True "in-call-plain-name" kPlainName
    [ (which, p.member, p.list) | (which, p) <- phrases ] `shouldBe`
      [ (which, member, Just "`winning tickets`")
      | which <- ["language server", "browser"], member <- ["`the ticket` PLUS 1", "5 PLUS 1"] ]

  it "leaves a block comment out of what it says" $ do
    phrases <- phrasesIn "r" False "block-comment" kBlockComment
    length phrases `shouldBe` 2
    for_ phrases \ (_, p) -> do
      p.member `shouldBe` "n"
      p.items `shouldBe` Just ["1", "2", "3"]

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
    length phrases `shouldBe` 2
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
        [ p.words | V.UBoolVar _ _ _ _ _ _ (Just p) <- leavesIn f.body ] `shouldBe` [T.strip between]
      _ -> expectationFailure ("the @nlg of elem is no longer %x% <words> %list%: " <> T.unpack template)

  it "is not read as a phrase when it is a rule of the user's own called elem" $ do
    (ver, tc) <- checkSource "elem-own" kOwnElem
    for_ (editorLadders ver tc) \ ladder -> do
      f <- either (fail . T.unpack) pure (ladder rule)
      [ () | V.UBoolVar _ _ _ _ _ _ (Just _) <- leavesIn f.body ] `shouldBe` []
      -- and the call was drawn open, as a rule of the file is
      [ () | V.UBoolVar _ _ _ _ _ (Just _) _ <- leavesIn f.body ] `shouldNotBe` []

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
        Right g -> [ () | V.UBoolVar _ _ _ _ _ _ (Just _) <- leavesIn g.body ] `shouldBe` []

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

-- | The unique of a rule of the file, by its name.
ruleUnique :: TypeCheckResult -> T.Text -> Maybe Int
ruleUnique tc name = (\ (MkDecide _ _ (MkAppForm _ n _ _) _) -> (getUnique n).unique) <$> ruleNamed tc name

rule :: T.Text
rule = "`may enter without a visa`"

-- | Each fixture, its name and source, the label of its call of elem (the call
-- as the drawing printed it before the phrase), the field of the input it
-- reads, and the rules of the file it names (the call's atom is of what it
-- reads: the input, and a name that is not worked out as a local one is).
elemFixtures :: [(String, T.Text, T.Text, T.Text, [T.Text])]
elemFixtures =
  [ ("k1-written-out", kWrittenOut, "elem OF (applicant's nationality), (LIST Singapore, Malaysia, Brunei)", "nationality", [])
  , ("k2-named-list", kNamedList, "elem OF (applicant's nationality), `ASEAN founders`", "nationality", ["`ASEAN founders`"])
  , ("k3-input-list", kInputList, "elem OF \"smuggling\", (applicant's `listed offences`)", "listed offences", [])
  ]

fixtures :: [(String, T.Text)]
fixtures = [ (stem, source) | (stem, source, _, _, _) <- elemFixtures ]

-- | The phrase of each box that has one, in each editor ladder, with the
-- ladder's name: in the rule of the fixture that the may-enter rule is.
phrasesOf :: String -> T.Text -> IO [(String, V.MemberPhrase)]
phrasesOf = phrasesIn rule False

-- | 'phrasesOf', for the rule with this name, and only for the boxes inside a
-- call drawn open if asked.
phrasesIn :: T.Text -> Bool -> String -> T.Text -> IO [(String, V.MemberPhrase)]
phrasesIn name inCalls stem source = do
  (ver, tc) <- checkSource ("elem-" <> stem) source
  fmap concat $ for (zip ["language server", "browser"] (editorLadders ver tc)) \ (which, ladder) -> do
    f <- either (fail . T.unpack) pure (ladder name)
    let boxes = if inCalls then concat [ leavesIn x | V.UBoolVar _ _ _ _ _ (Just x) _ <- leavesIn f.body ] else leavesIn f.body
    case [ p | V.UBoolVar _ _ _ _ _ _ (Just p) <- boxes ] of
      [] -> expectationFailure (which <> " has no box with a phrase") >> pure []
      ps -> pure [ (which, p) | p <- ps ]

-- | Every box of a ladder, the ones inside a call drawn open too.
leavesIn :: V.IRExpr -> [V.IRExpr]
leavesIn = \ case
  e@(V.UBoolVar _ _ _ _ _ x _) -> e : maybe [] leavesIn x
  V.And _ xs -> concatMap leavesIn xs
  V.Or _ xs -> concatMap leavesIn xs
  V.Not _ x -> leavesIn x
  V.App _ _ xs _ x -> concatMap leavesIn xs <> maybe [] leavesIn x
  V.Consider _ _ arms _ -> concat [ (case a.guard of V.ConditionGuard c -> leavesIn c; _ -> []) <> leavesIn a.body | a <- arms ]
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
