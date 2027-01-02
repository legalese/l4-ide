{-# LANGUAGE OverloadedStrings #-}

-- | The rule that a reader of L4 can rely on (legalese/l4-ide#1747):
--
-- /a rule is published only if its own declaration is the next thing after the
-- mark/, with nothing between the two but other annotations, comments and blank
-- lines.
--
-- Lists of places missed cases more than once, so this asks about every line. An
-- @\@export@ is put before every line of a few programs in turn, in several
-- columns, and at the end of every line, and what the parser marks as published
-- is compared with what the indentation says: the lines are read without the
-- parser ('startsAt'). Two rules on one line, and rules further to the right than
-- the GIVEN of their heading, are not read here; they are in
-- "MisplacedAnnotationSpec". Computed fields, which the checker makes into rules
-- later, are in neither.
--
-- To ask the same of other files, name a list of them (one path a line) in
-- @L4_PLACEMENT_FILES@. A file whose layout the indentation does not explain
-- without any mark is left out, and counted.
module AnnotationPlacementSpec (spec) where

import Base

import qualified Base.Text as Text
import qualified Data.Char as Char
import qualified Data.List as List
import L4.Annotation
import L4.Export (isExportedDecide)
import L4.Parser (execProgramParser)
import L4.Parser.ResolveAnnotation (Warning (..))
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))
import L4.Syntax
import System.Environment (lookupEnv)
import Test.Hspec

-- | What begins on a line, by the indentation.
data Start
  = ARule
  | ALaterClause
    -- ^ A second definition of the name above it: a clause, or an overload,
    -- whose mark is read later ('L4.TypeCheck.separateOverloads').
  | SomethingElse
  deriving stock (Eq, Show)

-- | The lines on which something begins, counted from 1. A line that is
-- indented more than the thing above it is part of it, and so is the line after
-- a @GIVEN@ or a @GIVETH@.
startsAt :: [Text] -> [(Int, Start)]
startsAt ls = go Nothing "" [ (n, l) | (n, l) <- zip [1 ..] ls, isCode l ]
 where
  go :: Maybe (Int, Bool) -> Text -> [(Int, Text)] -> [(Int, Start)]
  go _ _ [] = []
  -- A heading ends with its line, or with its GIVEN: a GIVEN that comes first
  -- below it and is indented more is the heading's and not a rule's.
  go Nothing _ ((n, l) : rest)
    | isHeading l = (n, SomethingElse) : case rest of
        (_, g) : after' | firstWord g == "GIVEN", indent g > indent l -> go (Just (indent g, False)) "" after'
        _ -> go Nothing "" rest
  go (Just (c, _)) _ ls'@((_, l) : _) | indent l <= c, isHeading l = go Nothing "" ls'
  go open above ((n, l) : rest)
    | Just (c, signature) <- open, indent l > c || (signature && indent l == c) =
        case () of
          _ | not signature || indent l > c || inSignature l -> go open above rest
            -- the head of the rule, or the DECLARE, that the signature is of
            | otherwise -> go (Just (c, False)) (nameOn l) rest
    | inSignature l = (n, kindBelow rest (indent l)) : go (Just (indent l, True)) "" rest
    | otherwise =
        let name = nameOn l
        in (n, if kind l == ARule && name == above then ALaterClause else kind l) : go (Just (indent l, False)) name rest

  -- a signature is of what follows it at the same indentation
  kindBelow rest c = case [ l | (_, l) <- rest, indent l <= c, not (inSignature l) ] of
    l : _ | indent l == c -> kind l
    _ -> SomethingElse

  isHeading l = Text.isPrefixOf "§" (Text.stripStart l)

  kind l
    | isHeading l || Text.isPrefixOf "#" (Text.stripStart l) = SomethingElse
    | firstWord l `elem` ["IMPORT", "TIMEZONE", "DECLARE", "ASSUME"] = SomethingElse
    | otherwise = ARule

  inSignature l = firstWord l `elem` ["GIVEN", "GIVETH", "GIVES"]
  firstWord = Text.takeWhile Char.isAlpha . Text.stripStart
  nameOn l =
    let t = Text.stripStart l
        afterDecide = maybe t Text.stripStart (Text.stripPrefix "DECIDE " t)
    in if "`" `Text.isPrefixOf` afterDecide
        then Text.takeWhile (/= '`') (Text.drop 1 afterDecide)
        else Text.takeWhile (not . Char.isSpace) afterDecide

isCode :: Text -> Bool
isCode l = not (Text.null s || "--" `Text.isPrefixOf` s || "@" `Text.isPrefixOf` s)
 where s = Text.stripStart l

indent :: Text -> Int
indent = Text.length . Text.takeWhile (== ' ')

-- | The rules of a file, with the line each begins on, and the words each has if
-- it has any; and the number of warnings.
rulesOf :: [Text] -> Maybe ([(Int, Maybe Text)], Int)
rulesOf ls = case execProgramParser (toNormalizedUri (Uri "file:///annotation-placement-spec")) (Text.unlines ls) of
  Left _ -> Nothing
  Right (MkModule _ _ root, ws) -> Just ([ (r.start.line, wordsOf d) | d <- inSection root, Just r <- [rangeOf d] ], length [ () | DescNotUsed {} <- ws ])
 where
  inSection (MkSection _ _ _ _ ds) = concatMap inDecl ds
  inDecl = \ case
    Decide _ d -> [d]
    Section _ s -> inSection s
    _ -> []
  wordsOf d = (if isExportedDecide d then ("published: " <>) else id) . getDesc <$> view annDesc (getAnno d)

words' :: Text
words' = "words for the next one"

data Outcome = MkOutcome
  { places :: Int
  , faults :: [Text]
  , unread :: Int
    -- ^ Places where a line more makes a file that L4 does not read: above a ditto
    -- mark, or inside a list that is laid out over lines.
  }

-- | Ask about every place of a file, if its layout is one that the indentation
-- explains: the rules must begin where the parser says they do.
askFile :: Text -> [Text] -> Maybe Outcome
askFile file ls = do
  (rules, _) <- rulesOf ls
  let starts = startsAt ls
  guard (List.sort (map fst rules) == [ n | (n, ARule) <- starts ])
  pure (judge [ n | (n, Just _) <- rules ] file ls starts)

-- | Put the mark before every line, and at the end of every line of code, and
-- compare. Before a line it stands at the left edge, in the column of the line
-- of code below it, one column further right, where it does not count any more,
-- and eight.
-- The rules that begin on the lines given first have words of their own, and
-- either those or the mark's may be used.
judge :: [Int] -> Text -> [Text] -> [(Int, Start)] -> Outcome
judge own file ls starts =
  MkOutcome { places = length results, faults = concat (catMaybes results), unread = length (filter isNothing results) }
 where
  results =
    [ place i c
    | i <- [0 .. length ls]
    , let beneath = maybe 0 indent (find isCode (drop i ls))
    , c <- List.nub [0, beneath, beneath + 1, beneath + 8]
    ]
      <> [ atTheEnd i l | (i, l) <- numbered, isCode l ]
  numbered = zip [1 ..] ls
  mark = "@export " <> words'

  place :: Int -> Int -> Maybe [Text]
  place i c =
    let next = find (isCode . snd) (drop i numbered)
    in compared
        ("before line " <> Text.textShow (i + 1) <> " in column " <> Text.textShow (c + 1))
        (take i ls <> [Text.replicate c " " <> mark] <> drop i ls)
        [ (n + 1, n `elem` own) | Just (n, l) <- [next], lookup n starts == Just ARule, c <= indent l ]

  atTheEnd :: Int -> Text -> Maybe [Text]
  atTheEnd i l = compared ("at the end of line " <> Text.textShow i) (take (i - 1) ls <> [l <> " " <> mark] <> drop i ls) []

  -- the wrong things about one place, or nothing if the file is not read
  compared :: Text -> [Text] -> [(Int, Bool)] -> Maybe [Text]
  compared position marked want = do
    (rules, warnings) <- rulesOf marked
    let here = file <> ", a mark " <> position <> ": "
        got = [ n | (n, Just w) <- rules, "published: " `Text.isPrefixOf` w, words' `Text.isInfixOf` w ]
    pure $
      [ here <> "published the rule on line " <> Text.textShow n <> ", which is not the next thing" | n <- got, n `notElem` map fst want ]
        <> [ here <> "did not publish the rule on line " <> Text.textShow n <> (if warnings == 0 then ", and said nothing" else ", and only warned") | (n, False) <- want, n `notElem` got ]

spec :: Spec
spec = describe "an @export before every line, in turn" $ do
  for_ programs \ (name, src) ->
    it (Text.unpack name) $
      case askFile name src of
        Nothing -> expectationFailure "the indentation does not explain this file"
        Just o -> do
          o.faults `shouldBe` []
          o.unread `shouldBe` 0
          o.places `shouldSatisfy` (>= 2 * length src)

  it "finds a rule that is published where no rule should begin" $
    (judge [] "forms" forms []).faults `shouldSatisfy` any (Text.isInfixOf "published the rule")
  it "finds a rule that should be published and is not" $
    (judge [] "a heading taken for a rule" headings [ (n, ARule) | (n, _) <- startsAt headings ]).faults
      `shouldSatisfy` any (Text.isInfixOf "did not publish")

  files <- runIO (lookupEnv "L4_PLACEMENT_FILES")
  for_ files \ list ->
    it "the files of L4_PLACEMENT_FILES" $ do
      paths <- Text.lines <$> Text.readFile list
      os <- for paths \ p -> do
        t <- Text.readFile (Text.unpack p)
        let o = askFile p (Text.lines t)
            size = maybe 0 (\ r -> r.places + r.unread + Text.length (Text.concat r.faults)) o
        -- one file is done before the next is read: a parsed file is large
        size `seq` pure o
      let done = catMaybes os
      Text.putStrLn ("PLACEMENT files " <> Text.textShow (length done) <> " of " <> Text.textShow (length os) <> ", places " <> Text.textShow (sum (map (.places) done)) <> ", not read with the mark " <> Text.textShow (sum (map (.unread) done)))
      concatMap (.faults) done `shouldBe` []

programs :: [(Text, [Text])]
programs =
  [ ("rules in every form", forms)
  , ("headings, a section's GIVEN, and IMPORT", headings)
  , ("directives with LET, WHERE, IF and CONSIDER", directives)
  , ("types, assumed terms and clauses", typesAndClauses)
  , ("a contract", contract)
  ]

forms, headings, directives, typesAndClauses, contract :: [Text]
forms =
  [ "-- Rules."
  , "GIVEN salary IS A NUMBER"
  , "      -- a comment between two inputs"
  , "      years IS A NUMBER"
  , "GIVETH A NUMBER"
  , "DECIDE `the bonus` salary years IS"
  , "  IF years AT LEAST 2"
  , "  THEN LET rate BE 3"
  , "       IN salary TIMES rate PLUS extra"
  , "  ELSE 0"
  , "  WHERE"
  , "    extra MEANS LET base BE 1 IN base"
  , "    GIVEN n IS A NUMBER"
  , "    GIVETH A NUMBER"
  , "    helper n MEANS n"
  , ""
  , "GIVETH A NUMBER"
  , "`the margin` MEANS 3"
  , "DECIDE `is open` IF TRUE"
  , ""
  , "`the other margin` MEANS"
  , "  4"
  , "    PLUS 1"
  , ""
  , "GIVEN n IS A NUMBER"
  , "`twice` n MEANS n TIMES 2"
  ]
headings =
  [ "IMPORT prelude"
  , "IMPORT daydate"
  , ""
  , "§ `Part 1`"
  , "  GIVEN rate IS A NUMBER"
  , "        rates IS A LIST OF"
  , "                     NUMBER"
  , ""
  , "`the fee` MEANS rate TIMES 2"
  , ""
  , "§§ `Part 1 a` AKA `the first part`"
  , ""
  , "§ `Part 2`"
  , ""
  , "GIVEN x IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`the cost` x MEANS x PLUS 1"
  , ""
  , "§ `Part 3`"
  , ""
  , "  GIVEN hours IS A NUMBER"
  , "  GIVETH A NUMBER"
  , "  `the pay` hours MEANS hours TIMES 2"
  , ""
  , "  `the leave` MEANS"
  , "    3"
  , ""
  , "§"
  , "DECIDE `the rent` IS 4"
  ]
directives =
  [ "`the margin` MEANS 9"
  , "#EVAL LET k BE 3 IN `the margin` PLUS k"
  , "`the cost` MEANS 3"
  , ""
  , "#EVAL"
  , "  IF `the margin` GREATER THAN 2"
  , "  THEN LET k BE 1 IN k"
  , "  ELSE 0"
  , "#CHECK `the cost`"
  , "#ASSERT LET two BE 2"
  , "            three BE 3"
  , "        IN two LESS THAN three"
  , "GIVEN m IS A MAYBE NUMBER"
  , "GIVETH A NUMBER"
  , "`or none` m MEANS"
  , "  CONSIDER m"
  , "  WHEN JUST n THEN n"
  , "  WHEN NOTHING THEN LET none BE 0 IN none"
  , "#EVAL `or none` (JUST 3)"
  , "`the last` MEANS 1"
  , "#CHECK LET k BE 2 IN k"
  ]
typesAndClauses =
  [ "DECLARE Colour IS ONE OF"
  , "  Red"
  , "  Green HAS"
  , "    shade IS A NUMBER"
  , "`the first` MEANS 1"
  , "DECLARE Person HAS"
  , "  name IS A STRING"
  , "  age IS A NUMBER"
  , "`the second` MEANS 2"
  , "DECLARE Money IS NUMBER"
  , "ASSUME limit IS A NUMBER"
  , "`the third` MEANS 3"
  , "GIVEN c IS A Colour"
  , "GIVETH A NUMBER"
  , "DECIDE `colour code` Red IS 1"
  , "DECIDE `colour code` (Green s) IS s"
  , "`the fourth` MEANS 4"
  ]
contract =
  [ "DECLARE Party IS ONE OF Seller, Buyer"
  , "DECLARE Act IS ONE OF ship, pay"
  , ""
  , "GIVETH A DEONTIC Party Act"
  , "`the sale` MEANS"
  , "  PARTY Seller"
  , "  MUST ship"
  , "  WITHIN LET days BE 10 IN days"
  , "  HENCE"
  , "    PARTY Buyer"
  , "    MUST pay"
  , "    WITHIN 10"
  , "    HENCE FULFILLED"
  , "  LEST BREACH"
  , ""
  , "#TRACE `the sale` AT 0 WITH"
  , "  PARTY Seller DOES ship AT LET day BE 3 IN day"
  , "  PARTY Buyer DOES pay AT 5"
  , ""
  , "`the price` MEANS 100"
  ]
