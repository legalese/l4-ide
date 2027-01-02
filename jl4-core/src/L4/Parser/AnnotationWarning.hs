-- | What the parser's annotation warnings ('Resolve.Warning') say, and where.
--
-- In jl4-core rather than in the language server, so that every surface that
-- checks a module reports them in the same words: the editor and @l4 check@
-- through the language server, and the web editor through 'L4.API.l4Check',
-- which has no language server under it.
module L4.Parser.AnnotationWarning
  ( annotationWarningCode
  , annotationWarningMessage
  , annotationWarningSpan
  ) where

import Base
import qualified Base.Text as Text

import L4.Annotation (AnnoElement_ (..), Anno_ (..), ConcreteSyntaxNode_ (..), CsnCluster_ (..), HasSrcRange (..), emptyAnno)
import L4.Lexer (LangTag (..), TAnnotations (..), TokenType (..), computedPayload)
import L4.Parser.ArithGrouping (ArithTree (..))
import L4.Parser.ResolveAnnotation (ArithLayoutChange (..), DefinitionKind (..), DescSpot (..), NlgWithSpan, NotReachChange (..), UnusedDescPlace (..), Warning (..), WithSpan (..))
import qualified L4.Parser.ResolveAnnotation as Resolve
import L4.Parser.SrcSpan
import qualified L4.Print as Print
import L4.Syntax

-- | The stable diagnostic code of an annotation warning. See
-- 'L4.TypeCheck.Types.checkErrorCode' for what a code promises. No wildcard, so
-- that a new warning has to be given a code.
annotationWarningCode :: Warning -> Text
annotationWarningCode = \ case
  NotAttached {}     -> "lint/annotation-not-attached"
  UnknownLocation {} -> "lint/annotation-without-location"
  EmptyNlg {}        -> "lint/empty-nlg"
  Ambiguous {}       -> "lint/ambiguous-nlg"
  LangOverridden {}  -> "lint/lang-overridden"
  LoneLangTag {}     -> "lint/lone-lang-tag"
  SpacedSlot {}      -> "lint/spaced-nlg-slot"
  RefUnattached {}   -> "lint/ref-not-attached"
  RefTrailing {}     -> "lint/ref-after-code"
  RefNoLocation {}   -> "lint/annotation-without-location"
  FixityAnnotationMisplaced {}         -> "lint/fixity-not-attached"
  FixityAnnotationNoLocation {}        -> "lint/annotation-without-location"
  NonassertableAnnotationMisplaced {}  -> "lint/nonassertable-not-attached"
  NonassertableAnnotationSameLine {}   -> "lint/nonassertable-same-line"
  NonassertableAnnotationSuperseded {} -> "lint/nonassertable-superseded"
  NonassertableAnnotationNoLocation {} -> "lint/annotation-without-location"
  -- codes decided by Claude 2026-11-22, pending Meng's review
  EndsBecauseAnnotationMisplaced {}    -> "lint/ends-because-not-attached"
  EndsBecauseAnnotationSameLine {}     -> "lint/ends-because-same-line"
  EndsBecauseAnnotationSuperseded {}   -> "lint/ends-because-superseded"
  EndsBecauseAnnotationNoLocation {}   -> "lint/annotation-without-location"
  -- decided by Claude 2026-12-17, pending Meng's review: the transition
  -- warning of SET-OPERATORS-SPEC §18.4 (R-NOT-2, Q3), one release only
  NotReachChanged {}                   -> "lint/not-reach-changed"
  -- decided by Claude 2026-12-23, pending Meng's review (legalese/l4-ide#1234)
  ArithLayoutChanged {}                -> "lint/arithmetic-layout-changed"
  -- decided by Claude 2027-01-02, pending Meng's review (legalese/l4-ide#1747)
  DescNotUsed {}                       -> "lint/misplaced-annotation"

annotationWarningMessage :: Warning -> Text
annotationWarningMessage = \ case
  NotAttached _ ->
    "Not attached to any valid syntax node."
  UnknownLocation nlg -> Text.unlines
    [ "The following NLG Annotation has no source location. This might be an internal compiler error."
    , "```"
    , Print.prettyLayout nlg
    , "```"
    ]
  EmptyNlg name _ ->
    "This @nlg annotation has no text, so it is ignored: "
      <> Print.prettyLayout name
      <> " would otherwise render as nothing at all, because an annotation replaces what it annotates."
  Ambiguous name mtag nlgs -> Text.unlines $
    ( case mtag of
        -- Every parsed annotation carries a language by the time it gets
        -- here: an untagged one is stamped with the module's `@lang`, or with
        -- `en`. So the hint has to cover BOTH shapes at once — it is wrong to
        -- say "tag these" to someone who already tagged them `:he` twice, and
        -- wrong to talk about `en` without saying where `en` came from.
        Just (MkLangTag tag) ->
          [ "More than one NLG annotation in language `" <> tag <> "` attached to: "
              <> Print.prettyLayout name
          , "An untagged @nlg counts as the module's language (@lang, or `en` by default), so two untagged ones collide here too. Renderings in different languages need different tags."
          ]
        -- Only an annotation we could not parse reaches here without one.
        Nothing ->
          [ "More than one NLG annotation attached to: " <> Print.prettyLayout name ]
    ) <>
    [ "The following annotations would be attached:"
    , ""
    ] <> [ "* `" <> Print.prettyLayout n.payload <> "`" | n <- nlgs]
  LangOverridden overriddenLine winningLine ->
    let langOf (MkLangTag tag) = tag
    in Text.unlines
      [ "This module declares two different languages with @lang: `" <> langOf overriddenLine.payload
          <> "` here and `" <> langOf winningLine.payload
          <> "` on line " <> Text.pack (show winningLine.range.start.line) <> "."
      , "L4 uses the last @lang in the file, so the module's language is `" <> langOf winningLine.payload
          <> "` and this line has no effect. Keep one @lang line."
      ]
  LoneLangTag name mrule nlg (Just (MkLangTag declared)) ->
    let tag = tagOf nlg
    in Text.unlines
      [ "`@nlg:" <> tag <> "` tags " <> wordingOf name mrule <> " as language `" <> tag
          <> "`, but it is " <> ownerOf name mrule <> "'s only wording and the module declares `@lang " <> declared
          <> "`: `" <> tag <> "` and `" <> declared <> "` differ only in case."
      , "Tags are compared exactly, so `" <> tag <> "` is not `" <> declared <> "`. Write `@nlg:" <> declared
          <> "`, or leave the tag off, since a wording with no tag is already in `" <> declared <> "`."
      ]
  LoneLangTag name mrule nlg Nothing ->
    let tag = tagOf nlg
    in Text.unlines
      [ "`@nlg:" <> tag <> "` tags " <> wordingOf name mrule <> " as language `" <> tag
          <> "`, but it is " <> ownerOf name mrule <> "'s only wording, and nothing else in the module makes `"
          <> tag <> "` a language: no `@lang " <> tag
          <> "` line declares it, and nothing has a wording in it beside one in another language."
      , "A tag tells apart wordings of one rule in different languages. If `" <> tag
          <> "` is the first word of the sentence, write `@nlg " <> tag
          <> " …` with no colon. If the wording is in `" <> tag <> "`, add `@lang " <> tag
          <> "`, or give " <> ownerOf name mrule <> " a wording in another language too."
      ]
  SpacedSlot written name ->
    Text.unlines
      [ "This wording has `" <> written.payload <> "`, with spaces inside the percent signs, so it prints as plain text."
      , "A slot is written `%" <> name <> "%`, with no spaces. For a percent sign meant literally, write `\\%`."
      ]
  RefUnattached r ->
    Resolve.refUnattachedMessage r.payload
  RefTrailing r code ->
    Resolve.refTrailingMessage r.payload code
  RefNoLocation ref ->
    Resolve.refNoLocationMessage ref
  FixityAnnotationMisplaced _ ->
    "This fixity annotation is not on the line directly above a binary operator definition, so it is ignored. Put @infixl / @infixr / @infix immediately above the operator's definition."
  FixityAnnotationNoLocation _ ->
    "A fixity annotation has no source location. This might be an internal compiler error."
  NonassertableAnnotationMisplaced _ ->
    "This @nonassertable sits inside a definition's body, or after the last construct of the file, so no definition carries it. Write it on a line of its own above the definition's GIVEN, or directly above its MEANS or DECIDE. A definition inside a WHERE or LET block cannot carry it yet."
  NonassertableAnnotationSuperseded _ ->
    "Two or more @nonassertable marks sit above one construct; this one is an earlier one and is ignored, since the closest to the construct is the one that counts. One mark is enough."
  NonassertableAnnotationSameLine _ ->
    "This @nonassertable shares its line with another construct, so nothing carries it. Put it on a line of its own above the definition it is meant for."
  NonassertableAnnotationNoLocation _ ->
    "A @nonassertable annotation has no source location. This might be an internal compiler error."
  EndsBecauseAnnotationMisplaced _ ->
    "This @ends-because sits inside a definition's body without being directly above a definition in a WHERE or LET block, or after the last construct of the file, so no definition carries it. Write it on a line of its own above the definition's GIVEN, or directly above its MEANS or DECIDE."
  EndsBecauseAnnotationSuperseded _ ->
    "Two or more @ends-because marks sit above one construct; this one is an earlier one and is ignored, since the closest to the construct is the one that counts. One mark is enough."
  EndsBecauseAnnotationSameLine _ ->
    "This @ends-because shares its line with another construct, so nothing carries it. Put it on a line of its own above the definition it is meant for."
  EndsBecauseAnnotationNoLocation _ ->
    "An @ends-because annotation has no source location. This might be an internal compiler error."
  NotReachChanged change -> notReachChangedMessage change.payload
  ArithLayoutChanged change -> arithLayoutChangedMessage change.payload
  DescNotUsed mark place -> descNotUsedMessage mark.payload place
 where
  tagOf :: NlgWithSpan -> Text
  tagOf nlg = maybe "" (\ (MkLangTag t) -> t) (nlgLangTag nlg.payload)

  -- A wording written after an input in a rule's head is the rule's sentence,
  -- so the message names the rule, and says where the wording is.
  wordingOf :: Name -> Maybe Name -> Text
  wordingOf name = \ case
    Just rule -> "the sentence of " <> quoted rule <> ", written after its input " <> quoted name <> ","
    Nothing   -> "the wording on " <> quoted name

  ownerOf :: Name -> Maybe Name -> Text
  ownerOf name = quoted . fromMaybe name

-- | A name in backticks whether or not L4 needs them, so that two names in one
-- sentence read alike.
quoted :: Name -> Text
quoted n = let t = Print.prettyLayout n in if "`" `Text.isPrefixOf` t then t else "`" <> t <> "`"

-- | Where a warning points, or 'Nothing' when it has no place in the source.
annotationWarningSpan :: Warning -> Maybe SrcSpan
annotationWarningSpan = \ case
  NotAttached nlg         -> Just nlg.range
  UnknownLocation _       -> Nothing
  EmptyNlg _ nlg          -> Just nlg.range
  Ambiguous name _ _      -> fromSrcRange <$> rangeOf name
  LangOverridden line _   -> Just line.range
  LoneLangTag _ _ nlg _   -> Just nlg.range
  SpacedSlot written _    -> Just written.range
  RefUnattached r         -> Just r.range
  RefTrailing r _         -> Just r.range
  RefNoLocation _         -> Nothing
  FixityAnnotationMisplaced fx         -> Just fx.range
  FixityAnnotationNoLocation _         -> Nothing
  NonassertableAnnotationMisplaced na  -> Just na.range
  NonassertableAnnotationSameLine na   -> Just na.range
  NonassertableAnnotationSuperseded na -> Just na.range
  NonassertableAnnotationNoLocation _  -> Nothing
  EndsBecauseAnnotationMisplaced eb    -> Just eb.range
  EndsBecauseAnnotationSameLine eb     -> Just eb.range
  EndsBecauseAnnotationSuperseded eb   -> Just eb.range
  EndsBecauseAnnotationNoLocation _    -> Nothing
  NotReachChanged change               -> Just change.range
  ArithLayoutChanged change            -> Just change.range
  DescNotUsed mark _                   -> Just mark.range

-- | The warning for an @\@export@, a @\@desc@ or a @\@nonexhaustive@ that
-- stands where nothing takes it (legalese/l4-ide#1747): where it is, and where
-- it would be used. The words are those of the one for a later clause
-- ('L4.TypeCheck.Types.ClauseAnnotationUnused').
descNotUsedMessage :: Desc -> UnusedDescPlace -> Text
descNotUsedMessage (MkDesc ann _) place = Text.intercalate "\n" $ case place of
  InDefinition defKind name TooFarRight home ->
    ("This " <> mark <> " is above " <> quoted name <> ", but too far to the right, so it is not used.")
      : if isForA defKind then ["If it is for " <> quoted name <> ", begin it where the line below it begins.", "If not, move it to the one it is for, or remove it."] else advice defKind home
  InDefinition _ name FarAbove _ ->
    ("This " <> mark <> " is above " <> quoted name <> ", but too far to the right and not directly above it, so it is not used.") : whatItIsFor
  InDefinition defKind name spot home ->
    ("This " <> mark <> " is " <> spotText name spot <> ", where it is not used.") : advice defKind home
  InDirective ->
    ("This " <> mark <> " is inside a directive, where it is not used.") : whatItIsFor
  NotDirectlyAbove name ->
    ("This " <> mark <> " is above " <> quoted name <> ", but not on a line of its own directly above it, so it is not used.") : whatItIsFor
  BelowTheLast ->
    ("This " <> mark <> " is below the last definition of the file, where it is not used.") : whatItIsFor
  AtItem called name ->
    ("This " <> mark <> " is at the " <> called <> " " <> quoted name <> ", where it is not used.") : whatItIsFor
  InsideItem called name ->
    ("This " <> mark <> " is inside the " <> called <> " " <> quoted name <> ", where it is not used.")
      : if mark == "@desc" then ["If it is for " <> quoted name <> ", put it on the line above, exactly where " <> quoted name <> " begins, or, if nothing follows " <> quoted name <> " on its last line, at the end of that line.", "If not, move it to the one it is for, or remove it."] else whatItIsFor
  RightOfItem called name ->
    [ "This " <> mark <> " is above the " <> called <> " " <> quoted name <> ", but begins further right, so it is not used."
    , "If it is for " <> quoted name <> ", begin it where " <> quoted name <> " begins."
    , "If it is for the last " <> called <> " of the line above it, put it at the end of that line."
    ]
  AboveSectionGiven ->
    [ "This " <> mark <> " is above the GIVEN of a heading, where it is not used."
    , "That GIVEN is indented more than the heading, so it is the heading's, and the rule begins below it."
    , if mark == "@desc" then "If it is for the rule, move it to above the rule's first line. If it is for an input, begin it exactly where that input begins, or, if the input is the last on its line, put it at the end of the line." else "Move it to above the rule's first line, or remove it."
    ]
  InSectionGiven ->
    ("This " <> mark <> " is inside the GIVEN of a heading, where it is not used.") : whatItIsFor
  Above what ->
    ("This " <> mark <> " is above " <> what <> ", where it is not used.") : whatItIsFor
  OnLineOf what ->
    ("This " <> mark <> " is on the line of " <> what <> ", where it is not used.") : whatItIsFor
 where
  -- as written: the parser reads the three as one kind of annotation
  mark = case [ a | AnnoCsn _ c <- ann.payload, t <- c.payload.tokens, TAnnotations a <- [computedPayload t] ] of
    TExport _ : _ -> "@export"
    TNonexhaustive _ : _ -> "@nonexhaustive"
    _ -> "@desc"

  spotText name = \ case
    Between opening later -> "between the " <> opening <> " and the " <> later <> " of " <> quoted name
    Within -> "inside " <> quoted name
    AtTheEnd -> "at the end of " <> quoted name
    TooFarRight -> "above " <> quoted name
    FarAbove -> "above " <> quoted name

  advice defKind home
    | mark == "@desc", TypeDeclaration <- defKind =
        [ "A type takes its @desc from above its " <> home <> ", a field from above the field or from the end of its last line, and a value takes none."
        , "Move it to the one it describes, or remove it."
        ]
    | Just taker <- takes defKind = [taker <> " takes its " <> mark <> " from above " <> (if home == "ASSUME" then "it" else "its " <> home) <> " only" <> ofInputs home <> ".", moveIt]
    | otherwise = ["An " <> mark <> " is for a rule, not for " <> notARule defKind <> ".", "Move it above the rule it is meant for, or remove it."]

  takes = \ case
    TopRule -> Just "A rule"
    LocalRule | mark /= "@export" -> Just "A definition in a WHERE or a LET"
    Assumption | mark == "@desc" -> Just "An ASSUME"
    _ -> Nothing

  -- an @desc under an input is likely to be the input's
  ofInputs home
    | mark == "@desc", home == "GIVEN" = ", and an input from above the input or from the end of its line"
    | otherwise = ""

  notARule = \ case
    TypeDeclaration -> "a type"
    Assumption -> "an ASSUME"
    _ -> "a definition in a WHERE or a LET"

  isForA defKind = isJust (takes defKind) || (mark == "@desc" && defKind == TypeDeclaration)

  -- Not "above what it is for": above the heading or the directive it stands
  -- on, it would be the next rule's.
  whatItIsFor
    | mark == "@desc" = ["An @desc is for a rule, a type, an input or a field.", "Move it to the one it describes, or remove it."]
    | otherwise = ["An " <> mark <> " is for a rule, and goes above the rule's first line.", moveIt]

  moveIt = "Move it there, or remove it."

-- | The transition warning for a tight @NOT@ (SET-OPERATORS-SPEC §18.4,
-- R-NOT-2, Q3): what the @NOT@ negates now, what it used to negate, and the
-- two spellings that keep each reading, and whether the value may change or
-- only the rendering does ('valueMayChange'). Only the operand is printed;
-- what follows the connective is not known here, and is written @…@.
notReachChangedMessage :: NotReachChange -> Text
notReachChangedMessage change = Text.unlines
  [ "NOT binds tighter than AND, OR, IMPLIES, UNLESS, RAND and ROR, so the " <> conn
      <> " on line " <> Text.pack (show change.connectiveLine) <> " is no longer part of what this NOT negates."
  , if change.valueMayChange
      then "Value may change: what moves out of the NOT is more than quoted text under one AND or one OR."
      else "Rendering only: what moves out of the NOT is quoted text, which does not change a rule's value, but a trace, a ladder diagram and `l4 render` show the NOT over less."
  , "This NOT now negates only"
  , ""
  , "  " <> operand
  , ""
  , "and the whole reads as"
  , ""
  , "  (" <> negated <> ") " <> conn <> " …"
  , ""
  , "Until this release, a connective indented further right than its NOT was inside it, and this read as"
  , ""
  , "  NOT (" <> operand <> " " <> conn <> " …)"
  , ""
  , "If that was the meaning, write those brackets in. If the new reading is the meaning, put brackets around the NOT and that alone, as above, and this warning goes."
  , "This warning is a one-release transition aid (SET-OPERATORS-SPEC §18.4, R-NOT-2, Q3)."
  ]
 where
  conn = change.connective
  -- Printed as the operand of a NOT, so that a group comes out bracketed:
  -- @(a AND b)@, never @a AND b@.
  negated = short (Print.prettyLayout (Not emptyAnno change.operand))
  operand = fromMaybe negated (Text.stripPrefix "NOT " negated)
  short t =
    let flat = Text.unwords (Text.words t)
    in if Text.length flat > 72 then Text.take 71 flat <> "…" else flat

-- | The warning for arithmetic over several lines (legalese/l4-ide#1234):
-- the layout groups a run of @PLUS@, @MINUS@, @TIMES@, @DIVIDED BY@ and
-- @MODULO@ otherwise than precedence would, as on one line, and the value can
-- differ. Both groupings are printed, every group of operators but the whole in
-- brackets, and what keeps each one.
arithLayoutChangedMessage :: ArithLayoutChange -> Text
arithLayoutChangedMessage change = Text.unlines
  [ "This arithmetic runs over more than one line, and L4 groups it by the columns of its operators and not by the usual precedence, so its value may not be what the same operators give on one line."
  , "Grouped by precedence, they read"
  , ""
  , "  " <> shown change.onOneLine
  , ""
  , "and the layout groups them as"
  , ""
  , "  " <> shown change.byLayout
  , ""
  , "If the layout's grouping is meant, put its brackets in. If the grouping by precedence is meant, put its brackets in, or write each operator at the start of its line, all in one column. Either way this warning goes."
  ]
 where
  -- A long run is shown with each operand cut to 24 characters, so that the
  -- grouping can still be read; past 400 characters in all, it is cut.
  shown tree
    | Text.length full <= 400 = full
    | Text.length abbreviated <= 400 = abbreviated
    | otherwise = Text.take 399 abbreviated <> "…"
   where
    full = render operandText tree
    abbreviated = render (cut 24 . operandText) tree

  cut n t = if Text.length t > n then Text.take (n - 1) t <> "…" else t

  -- every group of operators in brackets but the whole, so that the grouping
  -- can be read off the line
  render operand = \ case
    ArithOperand e -> operand e
    ArithNode w l r -> inner operand l <> " " <> w <> " " <> inner operand r

  inner operand = \ case
    t@ArithNode {} -> "(" <> render operand t <> ")"
    t -> render operand t

  -- An operand of more than one word outside names and strings (an operator
  -- expression, an IF, a call) is shown in brackets, so that it cannot be read
  -- as part of this run; one that is in brackets already is not bracketed twice.
  operandText e =
    let flat = Text.unwords (Text.words (Print.prettyLayout e))
    in if multiWord flat && not (wrapped flat) then "(" <> flat <> ")" else flat

  multiWord :: Text -> Bool
  multiWord = go Nothing . Text.unpack
   where
    go :: Maybe Char -> String -> Bool
    go _ [] = False
    go Nothing (c : cs)
      | c == ' ' = True
      | c == '`' || c == '"' = go (Just c) cs
      | otherwise = go Nothing cs
    go (Just q) (c : cs)
      | c == q = go Nothing cs
      | otherwise = go (Just q) cs

  -- Is the whole text one bracketed group: does the bracket it opens with close
  -- at its last character?
  wrapped :: Text -> Bool
  wrapped t = case Text.unpack t of
    '(' : cs -> go (1 :: Int) Nothing cs
    _ -> False
   where
    go :: Int -> Maybe Char -> String -> Bool
    go _ _ [] = False
    go depth Nothing (c : cs)
      | c == '`' || c == '"' = go depth (Just c) cs
      | c == '(' = go (depth + 1) Nothing cs
      | c == ')' = if depth == 1 then null cs else go (depth - 1) Nothing cs
      | otherwise = go depth Nothing cs
    go depth (Just q) (c : cs)
      | c == q = go depth Nothing cs
      | otherwise = go depth (Just q) cs
