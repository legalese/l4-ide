-- | Classify a 'L4.Relational.IR.RelProgram' into a 'L4.Blawx.IR.BlawxDoc'.
--
-- This layer is deliberately thin (BLAWX-EXPORT-SPEC R2): DNF, ANF,
-- aggregate recognition and guard-prefix materialisation already happened in
-- "L4.Relational.Lower". What remains here is /classification/ and the
-- target-lexical work the shared IR refuses to do:
--
-- * name mangling into Blawx atoms ('blawxAtom') + the injective, global
--   collision check (one namespace: categories, attributes, relationships,
--   constructors, skolems, string atoms — the atom IS the predicate in
--   Blawx), following the OpenFisca @pyIdent@\/@checkCollisions@ discipline;
-- * the one linear sort-recovery pass per clause (head → 'rpParams', 'RProj'
--   → 'rfSort', 'RCall' → callee 'rpResult', 'REval'\/aggregate → number,
--   'RFindAll' → list), driving @REq@\/@RNeq@ dispatch and declaration typing;
-- * negation dispatch by callee kind (R5): 'RInput' → classical @-p@,
--   'RComputed'\/'RAuxiliary' → the classical dual @-p@ built from the
--   decision's own rules ('dualise'), never NAF;
-- * skolemisation of query subjects (one constant per @(rqId, rvId)@);
-- * Blawx-specific rejections, each a named diagnostic: relationship arity
--   above 10, 'RUnstratified', 'RMod', non-integral literals while the R7
--   measurement gate holds, and equality\/disequality whose operand sort
--   contains a declared record ('recordIdentity', §11 W1).
--
-- == Decisions made here (P1 stage B), so nobody re-derives them
--
-- __The @REq@\/@RNeq@ dispatch__ (the choice "L4.Relational.IR" says every
-- emitter must make explicitly): an equality whose either operand is
-- /numeric/ — a number literal, or a variable whose recovered sort is
-- 'RSNum' — becomes @blawx_comparison(X,eq\/neq,Y)@ (CLP, per R7); every
-- other equality becomes unification @X = Y@ (@REq@) or
-- @blawx_diseq(X,Y)@ (@RNeq@). @=:=@-style arithmetic equality on an atom
-- would raise rather than fail, which is why the split is by operand sort
-- and not by operator. __An operand whose sort contains a declared record is
-- refused__ rather than dispatched at all ('recordIdentity', spec §11 W1): the
-- two languages disagree on what equality of a record /means/, so any answer
-- would be a guess. An @ASSUME@d abstract category is /not/ a declared record
-- for this purpose and still unifies. See that function's haddock.
--
-- __The boolean-projection peephole__: @'RProj' a f V@ over a
-- 'RSBool'-sorted field followed immediately by @'RUnify' V ('RTBool' b)@
-- collapses to the signed unary goal @f(A)@ \/ @-f(A)@ (classical — the
-- field is an input, so an absent input fails loudly, R5). The lowering
-- always emits the pair adjacently (the unify is the projection's first
-- use); a boolean projection consumed any other way is out of fragment and
-- rejected by name.
--
-- __Predicate classification__: params @[record\/enum]@ → attribute of that
-- category (unary when 'rpResult' is 'Nothing', binary otherwise); total
-- arity 3–10 otherwise → relationship; total arity ≤ 2 that is not
-- attribute-shaped (a list-recursive helper like @sumlist\/2@, or the
-- synthesised @member\/2@) → __no declaration block__, rules only: Blawx's
-- relationship blocks start at arity 3, and s(CASP) needs no declaration to
-- execute. The block-fidelity gap this leaves for such predicates is
-- recorded for P3 (they have no scenario-editor image either way). The one
-- shape that is not merely undeclared but __refused__ is an 'RInput' landing
-- in that last bucket: an input is a fact the scenario editor and the
-- interview must be able to state, and a fact with no category subject has no
-- block to state it in (see 'declarations').
--
-- __The two sources of 'RInput' are declared from different places.__ A
-- stored record field's block comes from the record ('fieldAttribute'); a
-- top-level @ASSUME@\'s comes from the classifier, through the same
-- 'attributeBlock', so the two spellings of one fact emit identical
-- declarations. Categories likewise come from @DECLARE@d records, @ASSUME@d
-- types ('rpgAbstract') and enums, in that order.
--
-- __Category guards__: every clause of a predicate with record- or
-- enum-sorted head parameters gets @cat(X)@ goals prepended, in parameter
-- order — the generator's rules always establish the subject's category
-- first, and the accepted exemplar does the same.
--
-- __@#pred@ NLG sourcing, R10__ (rewritten 2026-09-02, BLAWX-EXPORT-SPEC §11
-- W4). An @\@nlg@ on a decision or a record field now /is/ the declaration's
-- NLG: 'nlgChunks' cuts the linearised sentence at its slots and stores the
-- literal chunks in the block's prefix\/infix\/postfix fields, which is the
-- only shape Blawx has — it stores slot text around fixed placeholders, never
-- a sentence. Both slot spellings are accepted ('NlgSlot'), and a sentence
-- that cannot be cut at exactly the block's arity is refused by name rather
-- than silently half-used.
--
-- __This paragraph used to say it was impossible__, on the ground that
-- @%parameter%@ markers did not survive @L4.Relational.Lower.linearNlg@. They
-- did not; they do now — restoring the delimiters there (one line) was the
-- whole fix, and the field doc in "L4.Relational.IR" had promised them all
-- along.
--
-- Categories keep the synthesised form unconditionally, because the middle-end
-- carries no @\@nlg@ for a @DECLARE@\'s /own/ name (only for its fields), and
-- because the synthesis already matches Jason Morris\'s hand NLG on every
-- category of both his running examples. What is synthesised, when no
-- @\@nlg@ is written: category @"is a ⟨pretty⟩"@ (article by initial vowel),
-- boolean attribute postfix @⟨pretty⟩@, value attribute infix by
-- 'defaultInfix', relationship prefixes @""@\/@"and"@ with postfix
-- @"are related as ⟨pretty⟩"@ — all guaranteed non-empty in interior
-- positions (empty middles would emit the generator\'s preserved double
-- spaces) and quote-free (the @*_nlg@ facts carry slot text unescaped); the
-- same two guarantees are enforced on an authored sentence by 'nlgChunks'.
--
-- __Mangling__ ('blawxAtom'): strip backticks, split @camelCase@ at a
-- lower\/digit→upper boundary, map every non-ASCII-alphanumeric to a
-- separator, lowercase, join with @_@ (so @isVeteran@ → @is_veteran@,
-- @eligible for benefit@ → @eligible_for_benefit@). Non-ASCII letters are
-- dropped, not transliterated (no unicode-normalisation dependency; a name
-- that mangles to nothing gets the @p_@ prefix and, being shared, fails the
-- injectivity check loudly). A result that would end @_\d+@ gains a
-- trailing @x@ — the UI validator silently rewrites that suffix, which
-- would break the R12 fixpoint.
--
-- __Skolems__: one constant per @(rqId, rvId)@ — first letter of the
-- subject's category atom plus a 1-based per-letter, per-query ordinal
-- (@a1@); an ordinal that lands on a declared atom is bumped, not rejected
-- (renaming a synthesised constant is safe precisely because nothing else
-- names it; declared names are never renamed, per the OpenFisca
-- discipline). Reuse of the same constant across two tests is deliberate —
-- tests never load together.
--
-- == Stage-C decisions
--
-- __Bodyless clauses are fact blocks, not degenerate rules.__ A clause whose
-- converted body is empty (@running total([], 0)@ — a structural-recursion
-- base case with no record parameter, so no category guard either) would
-- reproduce the generator's own @\") :- .\"@, which is not consultable
-- Prolog and would break tier 1. Blawx has no empty-conditions rule in
-- practice — a user states such a base case as a standalone fact block — so
-- the clause lowers to 'L4.Blawx.IR.BFact' (possibly non-ground: a
-- universally quantified fact is ordinary Prolog and an ordinary block).
-- The cost is that the base case is not @according_to@-attributed to its
-- section; the bare predicate is what rules consume, so answers are
-- unchanged.
--
-- __Multi-goal @findall@ bodies are factored through a fresh auxiliary
-- predicate__ ('factorFindAlls', a pre-pass over the 'RelProgram'). Blawx's
-- @collect_list@ block renders its search stack via Blockly's
-- @statementToCode@, whose @scrub_@ concatenates chained blocks with NO
-- separator — so a multi-block search is not merely unfaithful, it is
-- garbage; the only block image of a conjunctive search is a single call to
-- a predicate defined by its own rule. The synthesised predicate is named
-- @\<decision\> generator@ (then @… generator b@, @c@ … within one
-- decision), is 'RAuxiliary', gets a dependency edge from its decision (so
-- R4 files it in the same section), and its clause is the factored body
-- verbatim.
--
-- __Dates are rejected by name.__ The middle-end carries a @DATE@-sorted
-- field as @'RSOpaque' \"DATE\"@; Blawx v1 rejects it with the named
-- diagnostic @dates (Blawx v1)@ pointing at @DATE-LIBRARY-SPEC.md@
-- (R-D1\/R-D4 record the eventual convention) rather than the generic
-- unknown-sort refusal.
--
-- == Review-pass decisions (P1 stage D)
--
-- __Titles are CLEAN-importable by construction__: suffix-only @.l4@ strip,
-- first character uppercased ('capitalizeFirst') — clean-law 0.0.4 (the
-- version Blawx pins) rejects a lowercase-initial title at import time,
-- which would make the whole @.blawx@ unimportable. A title whose first
-- character is not a letter (a digit-initial module basename) still fails
-- CLEAN's grammar; that residue is accepted as out of fragment.
--
-- __String atoms are program-globally injective__ ('stringAtomTable'):
-- distinct spellings mangling to one atom are rejected by name, and
-- skolemisation avoids the finished table, so no string can be conflated
-- with another string, a declared name, or a skolem constant.
--
-- __One @#abducible@ interview test per module__ ('interviewTest', R11 as
-- ruled) when the module has input predicates — of either source, so a module
-- with no @DECLARE@ at all still gets one; test-name slugs are checked for
-- uniqueness ('checkTestNames').
--
-- __A section's @rule_text@ falls back through the citation__: @\@desc@, then
-- @\@ref@, then the @\"Definition of x.\"@ stub (see 'lowerBlawx'). @\@nlg@
-- is not one of the fallbacks: it is the declaration's NLG (above), a
-- different artifact with a different consumer.
--
-- __The author pins the CLEAN section number by writing it__ (spec §11 W3, 2026-09-02):
-- if that chosen text opens with a CLEAN section index (decimal digits, a
-- period, then end-of-text or a space) the number is the section's, and the
-- numeral is consumed rather than repeated ('sectionNumbers'); failing that, a
-- citation that /ends/ in @\", s 4\"@ pins the same way ('citedSection', W3's
-- second spelling). Decisions that pin nothing keep the old behaviour exactly:
-- they take the lowest numbers no pin claims, in export order, so a module with
-- no pins still numbers 1..n.
--
-- __No emitted section text begins with a digit__ ('sectionTexts', 2026-09-02).
-- The @rule_text@ line is @\"\<n\>. \<text\>\"@ and clean-law's @insert_index@ is
-- @Suppress(DOT) + number@, so /our/ period plus a leading digit in the text is
-- read as one index and the whole document's eIds shift off the workspace names
-- — an orphaned canvas, invisible in the golden bytes. A text that pins nothing
-- and opens on a digit is therefore quoted; a text that pinned and whose
-- remainder still opens on an index is a sub-provision W3(b) leaves open, and is
-- refused by name.
module L4.Blawx.Lower
  ( lowerBlawx
  ) where

import Base
import Control.Applicative ((<|>))
import qualified Base.Map as Map
import qualified Base.Text as Text
import Data.Char
  (chr, isAlpha, isAlphaNum, isAsciiLower, isAsciiUpper, isDigit, isSpace, ord, toLower, toUpper)
import qualified Data.Set as Set

import L4.Blawx.IR
import L4.Nlg (unescapeNlgText)
import L4.Parser.SrcSpan (SrcRange)
import L4.Relational.IR
import L4.Syntax (Unique (..))

-- ---------------------------------------------------------------------------
-- Entry point
-- ---------------------------------------------------------------------------

-- | Lower a relational program to a Blawx document. Errors accumulate within
-- each stage (naming, classification, clauses, queries), following the shared
-- 'LowerError' convention; the stages themselves are sequential because each
-- consumes the previous stage's environment.
lowerBlawx :: RelProgram -> Either [LowerError] BlawxDoc
lowerBlawx prog0 = do
  checkStratified prog0
  -- Sort recovery for the factoring pre-pass needs the field tables, which do
  -- not depend on the pre-pass; the real environment is then rebuilt so the
  -- synthesised generator predicates go through the same mangling and
  -- collision check as everything else.
  env0 <- buildEnv prog0
  let prog1 = factorFindAlls env0 prog0
  -- A rule that negates a computed decision gets that decision's classical
  -- dual (see 'dualise'); the auxiliary predicates it mints join the program
  -- here, so they go through the same mangling and collision check as
  -- everything else. A program that negates no decision passes through
  -- untouched.
  env1a <- buildEnv prog1
  (prog, duals, dualAux) <- dualise env1a prog1
  env1b <- buildEnv prog
  let env1 = env1b { envDualised = Map.keysSet duals, envDualAux = dualAux }
  -- String-literal atoms are collected program-wide BEFORE any conversion:
  -- the mangling ("foo bar" → foo_bar) is not injective, so two distinct
  -- spellings landing on one atom must be a named rejection, not a silent
  -- conflation — and skolemisation must know every string atom up front so a
  -- minted constant can never coincide with one (see 'stringAtomTable').
  strTable <- stringAtomTable env1 prog
  let env = env1 { envStringAtoms = strTable }
  let exported = [ p | p <- prog.rpgPreds, p.rpExported ]
  when (null exported) $
    Left [ blawxErr "" Nothing LENoExport
             "no @export decision reached the Blawx classifier" ]
  -- R4 / §11 W3: choose each exported decision's section TEXT first (@desc,
  -- then @ref, then the stub), because the section NUMBER is read off the front
  -- of that same text. 'squash' runs before the pin recogniser so a citation
  -- that opens on its own line still presents its numeral first.
  let secTexts = [ (p, squash (fromMaybe (stubSection p) (p.rpDesc <|> p.rpRef)))
                 | p <- exported
                 ]
      numbered = sectionNumbers secTexts
      secOf0   = sectionAssignment prog [ (a.saPred, a.saNumber) | a <- numbered ]
      -- A helper 'dualise' minted completes one decision's complement, so it is
      -- filed with that decision and not with whichever export reached the
      -- decision first: its justification cites the provision that defines the
      -- decision.
      secOf    = foldl' (\m e -> case Map.lookup e.redFrom.rnUnique m of
                          Just n | e.redTo.rnUnique `Set.member` dualAux ->
                            Map.insert e.redTo.rnUnique n m
                          _ -> m)
                        secOf0 prog.rpgDeps
  -- one BSection per DISTINCT number, ascending, its text the remainders of the
  -- decisions that pinned it joined in export order (see 'sectionNumbers'), and
  -- guarded so it cannot extend the index we write in front of it
  -- ('sectionTexts'). A module with no pins yields 1..n in export order, which
  -- is what it yielded before pinning existed.
  secList <- sectionTexts numbered
  let firstSec = case secList of (n, _) : _ -> n; [] -> 1
  declBlocks <- declarations env prog
  ruleBySec  <- ruleBlocks env duals prog secOf firstSec
  qtests     <- collectE [ convertQuery env q | q <- prog.rpgQueries ]
  interview  <- interviewTest env prog exported
  let tests = qtests <> maybeToList interview
  checkTestNames tests
  let rootStacks =
        [ declBlocks | not (null declBlocks) ]
          <> [ enumFacts | let enumFacts = enumConstructorFacts env prog
             , not (null enumFacts) ]
      rootWs = [ MkBWorkspace { bwName = BRoot, bwStacks = rootStacks, bwComment = Nothing }
               | not (null rootStacks) ]
      secWs =
        [ MkBWorkspace
            { bwName   = bSec n
            , bwStacks = [ [b] | b <- Map.findWithDefault [] n ruleBySec ]
            , bwComment = Nothing
            }
        | (n, _) <- secList
        ]
      -- CLEAN's title grammar (clean-law 0.0.4, the version Blawx pins)
      -- requires the first word to start with an uppercase character; a
      -- lowercase title raises ParseException in RuleDoc.save() during the
      -- import view's pre_save signal, making the whole .blawx unimportable.
      -- So: suffix-only extension strip (never a global ".l4" substitution),
      -- then uppercase the first character — of the § heading too, since an
      -- unimportable title is worse than a re-cased one. Section eIds
      -- (sec_1..sec_n) do not depend on the title text.
      fallback = fromMaybe prog.rpgSource (Text.stripSuffix ".l4" prog.rpgSource)
      title = capitalizeFirst (fromMaybe fallback prog.rpgTitle)
  pure MkBlawxDoc
    { bdName       = title
    , bdRuleText   = MkBRuleText
        { brTitle    = title
        , brSections =
            [ MkBSection
                { bsNumber = n
                -- @\@desc@ first, then the @\@ref@ citation, then a stub. The
                -- citation is a worse section text than prose and a much better
                -- one than "Definition of x." — a corpus annotated for
                -- provenance rather than for explanation (a statute encoding
                -- with a @\@ref@ per section) gets its section headings for
                -- free, and R4's promise that a target-side answer lifts back
                -- to a citation stops depending on whether the author also
                -- wrote prose. 'refText' has already stripped the @\@ref@
                -- herald; 'squash' flattens a multi-line citation AND maps
                -- em\/en dashes to hyphens: CLEAN gives an em dash STRUCTURAL
                -- meaning in section bodies (a legislative sub-paragraph
                -- introduction), so a mid-text em dash silently swallows
                -- every following section into this one — measured 2026-08-19
                -- against the pinned clean-law: a 14-section rule_text whose
                -- section 1 contained "hearing—" produced an AKN with ONLY
                -- sec_1, breaking every later citation link (/rule/sec_N/
                -- 500s). Same family as 'capitalizeFirst''s title guard.
                --
                -- The text arrives already squashed and already stripped of the
                -- CLEAN index that pinned 'bsNumber', so the numeral clean-law
                -- re-emits as the section's @\<num\>@ is written exactly once.
                , bsText   = txt
                }
            | (n, txt) <- secList
            ]
        }
    , bdWorkspaces = rootWs <> secWs
    , bdTests      = tests
      -- import-only (the observed doc_selector labels); Mode-A export has
      -- none, so EmitXml falls through to its computed label
    , bdDocPartNames = mempty
    }
 where
  stubSection p = "Definition of " <> p.rpName.rnBase <> "."
  squash = Text.unwords . Text.words . Text.concatMap asciiFold

-- | Fold into clean-law's character set the punctuation legislation actually
-- contains, and leave everything else alone for 'sectionTexts' to refuse by
-- name. Two separate measurements live in this one table.
--
-- CLEAN gives an EM DASH structural meaning in section bodies (a legislative
-- sub-paragraph introduction), so a mid-text em dash silently swallows every
-- following section into this one — measured 2026-08-19 against the pinned
-- clean-law: a 14-section rule_text whose section 1 contained @hearing—@
-- produced an AKN with ONLY @sec_1@.
--
-- And clean-law's @legal_text@ is built from pyparsing's @printables@, which is
-- __ASCII-only__, so /any/ character above U+007F truncates the parse at that
-- point and orphans every later canvas — measured 2026-09-02 on a two-section
-- module, one non-ASCII character at a time: U+00A3, U+2019, U+00A7 and U+201C
-- each left clean-law yielding @['sec_1_section']@ against workspaces
-- @['sec_1_section', 'sec_2_section']@. That is the same defect the em-dash
-- fold exists for, reached by a third road, and it is why the residue is a
-- named refusal rather than a hope.
asciiFold :: Char -> Text
asciiFold = \case
  '\x2013' -> "-"      -- en dash
  '\x2014' -> "-"      -- em dash
  '\x2010' -> "-"      -- hyphen
  '\x2011' -> "-"      -- non-breaking hyphen
  '\x2018' -> "'"      -- left single quote
  '\x2019' -> "'"      -- right single quote (the apostrophe legislation.gov.uk serves)
  '\x201A' -> "'"
  '\x201B' -> "'"
  '\x2032' -> "'"      -- prime
  '\x201C' -> "\""     -- left double quote
  '\x201D' -> "\""     -- right double quote
  '\x201E' -> "\""
  '\x2026' -> "..."    -- ellipsis
  '\x00A0' -> " "      -- non-breaking space
  '\x2007' -> " "
  '\x2009' -> " "
  '\x202F' -> " "
  '\x00AD' -> ""       -- soft hyphen
  '\x200B' -> ""       -- zero-width space
  '\xFEFF' -> ""       -- byte-order mark
  '\x00A7' -> "s."     -- section sign
  c -> Text.singleton c

-- | Is this character one clean-law's @legal_text@ can carry? pyparsing's
-- @printables@ is @string.printable@ minus whitespace, restricted to ASCII; the
-- text has already been through @Text.words@, so space is the only whitespace
-- left.
cleanPrintable :: Char -> Bool
cleanPrintable c = c == ' ' || (c >= '!' && c <= '~')

-- | @U+00A3@ — for a diagnostic that has to name a character the reader cannot
-- see in their own terminal.
codepoint :: Char -> Text
codepoint c = "U+" <> Text.replicate (max 0 (4 - Text.length digits)) "0" <> digits
 where
  digits = go (ord c) ""
  go n acc
    | n < 16 = Text.singleton (hexDigit n) <> acc
    | otherwise = go (n `div` 16) (Text.singleton (hexDigit (n `mod` 16)) <> acc)
  hexDigit d = if d < 10 then chr (ord '0' + d) else chr (ord 'A' + d - 10)

-- | Blawx v1 rejects a non-stratified program with a named diagnostic: its
-- L4-oracle determinism obligation does not tolerate multiple stable models,
-- even though s(CASP) itself would (the middle-end records, this leg rejects
-- — the #258 §2.5 division of labour).
checkStratified :: RelProgram -> Either [LowerError] ()
checkStratified prog = case prog.rpgStrata of
  RStratified _ -> Right ()
  RUnstratified sccs ->
    Left
      [ blawxErr "" Nothing
          (LEUnsupported "unstratified negation (Blawx v1)")
          ( "a cycle through negation has more than one stable model, which the \
            \Blawx leg's determinism obligation cannot honour: "
              <> Text.intercalate "; "
                   [ Text.intercalate " -> " (map (.rnBase) scc) | scc <- sccs ]
          )
      ]

-- ---------------------------------------------------------------------------
-- Naming environment
-- ---------------------------------------------------------------------------

data Env = MkEnv
  { envAtoms     :: !(Map Unique BName)
    -- ^ every named entity's mangled atom, keyed by identity
  , envAtomTexts :: !(Set Text)
    -- ^ the occupied atom texts (skolems and string atoms must not land here)
  , envStringAtoms :: !(Map Text Text)
    -- ^ every string literal's atom → its source spelling, precollected over
    -- the whole program ('stringAtomTable'); injective by construction, and
    -- consulted by 'skolemise' so a skolem never lands on a string atom
  , envPredKind  :: !(Map Unique RPredKind)
  , envPredResult :: !(Map Unique (Maybe RSort))
  , envFieldSort :: !(Map Unique RSort)
  , envFieldCat  :: !(Map Unique RName)   -- ^ field → owning record
  , envDeclRecords :: !(Set Unique)
    -- ^ the @DECLARE … HAS@ record names, and only those. 'RSRecord' also
    -- carries an @ASSUME T IS A TYPE@ ("L4.Relational.IR": one constructor for
    -- both, because every declaration-side use wants \"a category named /n/\"),
    -- so a consumer that needs to tell a record from an abstract category looks
    -- the name up here — which is what 'recordInSort' does, and the reason
    -- 'recordIdentity' refuses the first and admits the second.
  , envDualised :: !(Set Unique)
    -- ^ the decisions whose classical dual @-p@ the lowering writes ('dualise'),
    -- empty until 'lowerBlawx' fills it. A negated decision outside this set has
    -- no lowering at all, and 'convertGoals' says so rather than writing @not p@.
  , envDualAux :: !(Set Unique)
    -- ^ the auxiliary predicates 'dualise' minted. Rules only, no declaration
    -- block: they are the lowering's own scaffolding, not something an author
    -- states a fact about, so they stay out of the ontology.
  }

buildEnv :: RelProgram -> Either [LowerError] Env
buildEnv prog = do
  atoms <- mangleAll entities
  pure MkEnv
    { envAtoms     = atoms
    , envAtomTexts = Set.fromList [ bNameText n | n <- Map.elems atoms ]
    , envStringAtoms = Map.empty   -- filled by 'stringAtomTable' in 'lowerBlawx'
    , envPredKind  = Map.fromList [ (p.rpName.rnUnique, p.rpKind) | p <- prog.rpgPreds ]
    , envPredResult = Map.fromList [ (p.rpName.rnUnique, p.rpResult) | p <- prog.rpgPreds ]
    , envFieldSort = Map.fromList
        [ (f.rfName.rnUnique, f.rfSort) | r <- prog.rpgRecords, f <- r.rrFields ]
    , envFieldCat  = Map.fromList
        [ (f.rfName.rnUnique, r.rrName) | r <- prog.rpgRecords, f <- r.rrFields ]
    , envDeclRecords = Set.fromList [ r.rrName.rnUnique | r <- prog.rpgRecords ]
    , envDualised  = Set.empty   -- filled by 'dualise' in 'lowerBlawx'
    , envDualAux   = Set.empty
    }
 where
  entities =
    [ (r.rrName, "record", r.rrProv.rpvRange) | r <- prog.rpgRecords ]
      <> [ (f.rfName, "field", Nothing) | r <- prog.rpgRecords, f <- r.rrFields ]
      -- An ASSUMEd TYPE is a category and needs an atom like any other: it is
      -- declared, it is the subject of its attributes' blocks, and it must be
      -- in the injectivity check or a record and an assumed type spelled alike
      -- would silently become one category.
      <> [ (a.raName, "assumed type", a.raProv.rpvRange) | a <- prog.rpgAbstract ]
      <> [ (e.reName, "enum", e.reProv.rpvRange) | e <- prog.rpgEnums ]
      <> [ (c, "enum constructor", e.reProv.rpvRange)
         | e <- prog.rpgEnums, c <- e.reCons ]
      <> [ (p.rpName, "predicate", p.rpProv.rpvRange) | p <- prog.rpgPreds ]

-- | Mangle every entity once (an input predicate shares its field's 'Unique'
-- and therefore its atom) and check injectivity plus the reserved list.
mangleAll :: [(RName, Text, Maybe SrcRange)] -> Either [LowerError] (Map Unique BName)
mangleAll items =
  let (errs, _, byUnique) = foldl' step ([], Map.empty, Map.empty) items
  in  if null errs then Right byUnique else Left errs
 where
  step acc@(errs, byText, byUnique) (rn, what, rng)
    | Map.member rn.rnUnique byUnique = acc
    | otherwise =
        let atomT = blawxAtom rn.rnBase
        in case mkBName (Just rn.rnUnique) atomT of
             Nothing ->
               ( errs
                   <> [ blawxErr rn.rnBase rng
                          (LEUnsupported "unmanglable name (Blawx)")
                          ( "the " <> what <> " name `" <> rn.rnBase
                              <> "` mangles to `" <> atomT
                              <> "`, which is not a valid Blawx atom" ) ]
               , byText, byUnique )
             Just bn
               | isReservedAtom atomT ->
                   ( errs
                       <> [ blawxErr rn.rnBase rng
                              (LEUnsupported "reserved Blawx/Prolog name")
                              ( "the " <> what <> " name `" <> rn.rnBase
                                  <> "` mangles to the reserved atom `" <> atomT
                                  <> "` — rename it in the L4 source" ) ]
                   , byText, byUnique )
               | Just other <- Map.lookup atomT byText ->
                   ( errs
                       <> [ blawxErr rn.rnBase rng
                              (LEUnsupported "name collision (Blawx)")
                              ( "distinct L4 definitions `" <> other.rnBase
                                  <> "` and `" <> rn.rnBase
                                  <> "` both mangle to the Blawx atom `" <> atomT
                                  <> "` — rename one" ) ]
                   , byText, byUnique )
               | otherwise ->
                   ( errs
                   , Map.insert atomT rn byText
                   , Map.insert rn.rnUnique bn byUnique )

-- | See the module header for the algorithm and its deliberate limits.
blawxAtom :: Text -> Text
blawxAtom raw =
  let noTicks  = Text.filter (/= '`') raw
      split'   = camelSplit noTicks
      cleaned  = Text.map (\c -> if plainChar c then toLower c else ' ') split'
      joined   = Text.intercalate "_"
                   (filter (not . Text.null) (Text.split (\c -> c == ' ' || c == '_') cleaned))
      prefixed = case Text.uncons joined of
        Just (c, _) | isAsciiLower c -> joined
        _                            -> "p_" <> joined
  in  if trapSuffix prefixed then prefixed <> "x" else prefixed
 where
  plainChar c = isAsciiLower c || isAsciiUpper c || isDigit c || c == '_'
  -- the UI validator rewrites atoms ending @_\d+@; see 'mkBName'
  trapSuffix t =
    let ds = Text.takeWhileEnd isDigit t
    in  not (Text.null ds) && "_" `Text.isSuffixOf` Text.dropWhileEnd isDigit t

-- | @isVeteran@ → @is Veteran@; an upper run is left alone (@HTTPServer@ →
-- @h_t_t_p…@ is ugly but injective-safe, and no such name is in the corpus).
camelSplit :: Text -> Text
camelSplit t = Text.pack (go (Text.unpack t))
 where
  go (a : b : rest)
    | (isAsciiLower a || isDigit a) && isAsciiUpper b = a : ' ' : go (b : rest)
    | otherwise                                       = a : go (b : rest)
  go xs = xs

-- | The reserved list from @p1-design/emit-plan.md@ §10, verified against the
-- Blawx libraries at checkout @02eded1@.
isReservedAtom :: Text -> Bool
isReservedAtom t = "blawx_" `Text.isPrefixOf` t || t `Set.member` reservedAtoms

reservedAtoms :: Set Text
reservedAtoms = Set.fromList
  [ -- Blawx library predicates
    "holds", "according_to", "opposes", "overrules"
  , "date_compare", "date_add", "duration_compare"
  , "count_blawx_list", "sum_blawx_list", "average_blawx_list"
  , "min_blawx_list", "max_blawx_list"
    -- functor/sentinel atoms
  , "date", "datetime", "time", "duration", "bot", "eot", "user", "not_applicable"
    -- Prolog / s(CASP) syntax
  , "is", "not", "findall", "false", "true", "dynamic", "pred", "abducible"
  , "mod", "div", "rem"
  ]

atomOf :: Env -> RName -> Either [LowerError] BName
atomOf env rn = case Map.lookup rn.rnUnique env.envAtoms of
  Just bn -> Right bn
  Nothing ->
    Left [ blawxErr rn.rnBase Nothing LEUnbound
             ("`" <> rn.rnBase <> "` was not named by the Blawx mangling pass") ]

-- | Precollect every string literal in the program (clause heads and bodies,
-- query arguments, scenario facts, expected values) into an injective table
-- atom → source spelling. 'blawxAtom' is not injective (@"foo bar"@ and
-- @"Foo Bar"@ both mangle to @foo_bar@), so without this pass two distinct
-- strings would silently unify into one constant and change answers; a
-- collision — with another spelling or with a declared atom — is a named
-- rejection instead (a string is quoted verbatim in the source, so renaming
-- one is not ours to do). 'skolemise' consults the finished table so a
-- minted skolem constant can never land on a string atom either; the reverse
-- direction needs no check precisely because the table is complete before
-- the first skolem is minted.
stringAtomTable :: Env -> RelProgram -> Either [LowerError] (Map Text Text)
stringAtomTable env prog =
  let (allErrs, table) = foldl' step ([], Map.empty) (clauseStrs <> queryStrs)
  in  if null allErrs then Right table else Left allErrs
 where
  step (errs, tbl) (fn, s) =
    let atomT = blawxAtom s
    in  if atomT `Set.member` env.envAtomTexts
          then ( errs
                   <> [ blawxErr fn Nothing
                          (LEUnsupported "string literal collides with a declared name (Blawx)")
                          ( "the string literal \"" <> s <> "\" mangles to the atom `"
                              <> atomT <> "`, which is already a declared name — \
                                \rename the definition or change the string" ) ]
               , tbl )
          else case Map.lookup atomT tbl of
            Just other | other /= s ->
              ( errs
                  <> [ blawxErr fn Nothing
                         (LEUnsupported "string literal collision (Blawx)")
                         ( "distinct string literals \"" <> other <> "\" and \"" <> s
                             <> "\" both mangle to the Blawx atom `" <> atomT
                             <> "` and would be silently conflated — rewrite one" ) ]
              , tbl )
            _ -> (errs, Map.insert atomT s tbl)
  clauseStrs =
    [ (p.rpName.rnBase, s)
    | p <- prog.rpgPreds
    , cl <- p.rpClauses
    , s <- concatMap termStrs cl.rcHead <> concatMap goalStrs cl.rcBody
    ]
  queryStrs =
    [ ("#" <> q.rqId, s)
    | q <- prog.rpgQueries
    , s <- concatMap termStrs q.rqArgs
             <> concatMap (concatMap termStrs . (.rfaArgs)) q.rqFacts
             <> concatMap termStrs (maybeToList q.rqExpected)
    ]
  termStrs = \case
    RTStr s    -> [s]
    RTCons h t -> termStrs h <> termStrs t
    _          -> []
  goalStrs = \case
    RCall _ ts        -> concatMap termStrs ts
    RNotCall _ ts     -> concatMap termStrs ts
    RProj subj _ _    -> termStrs subj
    RUnify _ t        -> termStrs t
    RMatch _ _        -> []
    RCmp _ x y        -> termStrs x <> termStrs y
    REval _ _         -> []
    RFindAll _ body _ -> concatMap goalStrs body
    RAggregate {}     -> []

-- ---------------------------------------------------------------------------
-- findall factoring (see the module header: one block per search)
-- ---------------------------------------------------------------------------

data FacSt = MkFacSt
  { fasFresh :: !Int                 -- ^ next synthesised-'Unique' ordinal
  , fasCount :: !(Map Unique Int)    -- ^ generators minted per decision
  , fasAux   :: ![RPred]             -- ^ collected, in reverse mint order
  , fasDeps  :: ![RDepEdge]
  }

-- | Rewrite every multi-goal 'RFindAll' body into a single call to a fresh
-- 'RAuxiliary' predicate whose one clause is the body verbatim. The
-- generator's arguments are exactly the body's variables that are visible
-- outside it (the template included); body-local variables stay local.
factorFindAlls :: Env -> RelProgram -> RelProgram
factorFindAlls env prog =
  let (preds', st) =
        runState (traverse factorPred prog.rpgPreds) (MkFacSt 1 Map.empty [] [])
  in  prog
        { rpgPreds = preds' <> reverse st.fasAux
        , rpgDeps  = prog.rpgDeps <> reverse st.fasDeps
        }
 where
  factorPred p = do
    cls <- traverse (factorClause p) p.rpClauses
    pure p { rpClauses = cls }

  factorClause p cl = do
    let sorts = varSorts env p cl
        headIds = Set.fromList [ v.rvId | v <- concatMap termVars cl.rcHead ]
    body' <- goGoals p cl sorts headIds cl.rcBody
    pure cl { rcBody = body' }

  goGoals p cl sorts amb gs = traverse one (zip [0 :: Int ..] gs)
   where
    siblingIds i = Set.fromList
      [ v.rvId | (j, g) <- zip [0 ..] gs, j /= i, v <- goalVars g ]
    one (i, RFindAll tmpl body out) = do
      let inner = amb <> siblingIds i
                    <> Set.fromList [tmpl.rvId, out.rvId]
      body' <- goGoals p cl sorts inner body
      if length body' <= 1
        then pure (RFindAll tmpl body' out)
        else do
          let args =
                [ v
                | v <- nubOrdOn (.rvId) (concatMap goalVars body')
                , v.rvId `Set.member` inner
                ]
          nm <- mintGenerator p cl sorts args body'
          pure (RFindAll tmpl [RCall nm (map RTVar args)] out)
    one (_, g) = pure g

  mintGenerator p cl sorts args body' = do
    st <- get
    let k = 1 + Map.findWithDefault 0 p.rpName.rnUnique st.fasCount
        -- " b", " c", … from the second generator of one decision on; a bare
        -- ordinal would end the mangled atom @_\d+@ (the UI validator trap)
        suffix
          | k == 1    = ""
          | otherwise = " " <> Text.singleton (chr (ord 'a' + k - 1))
        base = p.rpName.rnBase <> " generator" <> suffix
        u = MkUnique
              { sort = 'b'   -- 'b' for Blawx; the middle-end's own mints use 'x'
              , unique = st.fasFresh
              , moduleUri = p.rpProv.rpvUnique.moduleUri
              }
        nm = MkRName { rnText = base, rnBase = base, rnUnique = u }
        auxPred = MkRPred
          { rpName      = nm
          , rpKind      = RAuxiliary
          , rpParams    =
              [ Map.findWithDefault (RSOpaque "findall generator argument")
                  v.rvId sorts
              | v <- args
              ]
          , rpResult    = Nothing
          , rpRecursion = RNonRecursive
          , rpClauses   =
              [ MkRClause
                  { rcHead        = map RTVar args
                  , rcBody        = body'
                  , rcGuardPrefix = 0
                  , rcProv        = cl.rcProv
                  }
              ]
          , rpExported  = False
          , rpDesc      = Just "findall generator, factored so the search is a single block"
          , rpNlg       = Nothing
          , rpRef       = Nothing
          , rpProv      = MkRProv { rpvUnique = u, rpvRange = cl.rcProv.rpvRange }
          }
    put st
      { fasFresh = st.fasFresh + 1
      , fasCount = Map.insert p.rpName.rnUnique k st.fasCount
      , fasAux   = auxPred : st.fasAux
      , fasDeps  =
          MkRDepEdge { redFrom = p.rpName, redTo = nm, redSign = RPositive }
            : st.fasDeps
      }
    pure nm

-- ---------------------------------------------------------------------------
-- Negated decisions: the classical dual (R5, #1177)
-- ---------------------------------------------------------------------------

-- | Give every computed decision that some rule negates a classical dual, so
-- that @NOT d(…)@ lowers to @-d(…)@ and never to @not d(…)@.
--
-- __Why not @not d@.__ Negation as failure succeeds whenever @d@ cannot be
-- shown, and one reason it cannot be shown is that an input @d@ reads was never
-- answered. The export then says \"yes\" where L4's own evaluator stops with
-- \"I needed to know the value of …\", and the header of every s(CASP) dump
-- promises the opposite (R5: an input that is neither asserted, denied nor abducible
-- yields no model). Negating an input is already classical, @-p@, which needs a
-- stated \"no\"; negating a decision now needs a /proved/ \"no\" in the same way.
--
-- __The dual.__ A decision is a disjunction of clauses, so @-d@ holds when every
-- clause fails, and a clause (a conjunction) fails at its first goal that fails
-- with everything before it holding. For each /test/ goal of a clause the dual
-- has one rule: the goals before it, unchanged and positive, then the
-- complement of the test —
--
-- * @p@ gives @-p@, and @-p@ gives @p@;
-- * a comparison gives the complementary operator (@=@ gives @blawx_diseq@);
-- * @not c@ gives @c@, and @c@ gives @-c@, recursively for a computed @c@;
-- * a boolean field gives the field's other sign.
--
-- A /producer/ is never complemented: a projection of a field, a call that returns
-- a value, an arithmetic goal, a collected list. It is functional, so it stays
-- positive in the prefix, and an unanswered field therefore still gives no
-- model. The prefix keeps the tests before the failing one as well, in the
-- clause's own order, and that is what stops the dual from answering where L4
-- is stuck on a guard: @IF a THEN b ELSE c@ is stuck on an unanswered @a@ even
-- when @b@ and @c@ are both false, and its two clauses are refuted by
-- @-a@ or @a, -b@, and by @a@ or @-a, -c@, none of which holds while @a@ is
-- unanswered.
--
-- __Size.__ One rule per test, so linear in the decision. A decision with one
-- clause writes those rules as the rules of @-d@. With several clauses each is
-- inlined into the single rule of @-d@ when it has one test, and otherwise
-- becomes an auxiliary predicate (@\<d\> clause 2 fails@) that holds when that
-- clause fails; @-d@ is then their conjunction. No conversion to conjunctive
-- normal form happens, so nothing is exponential.
--
-- __Where the export may say less than L4, and never more.__ L4 decides a
-- conjunction or a disjunction from either side (measured: @NOT (a AND FALSE)@
-- is TRUE with @a@ unanswered, and @NOT (a AND TRUE)@ is stuck on @a@), and the
-- export reads a clause in order, so for @NOT (a AND b)@ with @a@ unanswered
-- and @b@ denied L4 answers and the export has no model. An answer where L4
-- is stuck is what this pass exists to prevent: a model for @-d@ means every
-- clause was refuted, from answered inputs only, by a test that comes before
-- any test left unanswered. The shapes tried are in
-- @jl4\/examples\/blawx\/negated-decision*.l4@.
--
-- __What is refused, by name__, because the export does not build a complement
-- for it (for some of these a sound one exists):
--
-- * a recursive decision, or a head that is not distinct variables;
-- * a goal over a variable that no field or call of the clause fixes (an
--   existential choice: its complement is \"for every\");
-- * a collected list (@findall@) built from fields that are inputs, which is
--   silently short when an input is unanswered — the failure this pass exists
--   to remove;
-- * a boolean field that is not tested for TRUE or FALSE, or a bare boolean.
--
-- Nothing falls back to @not p@.
--
-- Decided by Claude 2026-12-25, accepted by Meng 2026-12-26. The ruled R5 (2026-08-18)
-- said NOT over a computed decision is @not p@ and left classical complements
-- for later \"driven by a corpus need\"; issue #1177 is that need, because the
-- ruled behaviour breaks the ruled header.
--
-- Returns the program with the auxiliary predicates appended (and a dependency
-- edge from each decision to its auxiliaries; 'lowerBlawx' files each auxiliary
-- in its decision's section, R4), the classical-negative rules per decision,
-- and the auxiliaries' identities.
dualise :: Env -> RelProgram -> Either [LowerError] (RelProgram, Map Unique [RClause], Set Unique)
dualise env prog
  | Map.null negators = Right (prog, Map.empty, Set.empty)
  | not (null final.dsErrs) = Left (reverse final.dsErrs)
  | otherwise =
      Right ( prog { rpgPreds = prog.rpgPreds <> reverse final.dsAux
                   , rpgDeps  = prog.rpgDeps <> reverse final.dsDeps
                   }
            , final.dsRules
            , Set.fromList [ p.rpName.rnUnique | p <- final.dsAux ]
            )
 where
  preds = Map.fromList [ (p.rpName.rnUnique, p) | p <- prog.rpgPreds ]

  isDecision n = case Map.lookup n.rnUnique env.envPredKind of
    Just RInput -> False
    Just _      -> True
    Nothing     -> False

  -- the decisions some clause negates, and the predicates that do it
  negators :: Map Unique [Text]
  negators = Map.fromListWith (flip (<>))
    [ (n.rnUnique, [p.rpName.rnBase])
    | p <- prog.rpgPreds
    , cl <- p.rpClauses
    , n <- notCalled cl.rcBody
    , isDecision n
    ]

  readers = inputReaders env prog
  collectors = openCollectors env prog readers

  -- fresh variables start above every id the middle-end minted
  firstFree = 1 + maximum
    ( 0 : [ v.rvId
          | p <- prog.rpgPreds
          , cl <- p.rpClauses
          , v <- concatMap termVars cl.rcHead <> concatMap goalVars cl.rcBody
          ] )

  final = execState (work (Map.keys negators)) MkDualSt
    { dsNext = firstFree, dsFresh = 1, dsDone = Set.empty
    , dsAux = [], dsDeps = [], dsRules = Map.empty, dsErrs = [], dsCalledBy = Map.empty }

  work [] = pure ()
  work (u : us) = do
    st <- get
    if u `Set.member` st.dsDone
      then work us
      else do
        put st { dsDone = Set.insert u st.dsDone }
        needs <- planDecision u
        modify' $ \st' -> st'
          { dsCalledBy = foldl' (\m n -> Map.insertWith (flip (<>)) n [u] m) st'.dsCalledBy needs }
        work (needs <> us)

  -- Plan one decision. Returns the decisions whose own negation the plan now
  -- needs (the complement of a call to @c@ is a negated call to @c@).
  planDecision u = case Map.lookup u preds of
    Nothing -> pure []
    Just d -> case shapeProblem d of
      Just why -> [] <$ refuse d why
      Nothing ->
        let perClause = [ (i, dualBodies env readers collectors cl) | (i, cl) <- zip [1 :: Int ..] d.rpClauses ]
            problems = [ "in its clause " <> Text.textShow i <> " " <> why | (i, Left why) <- perClause ]
            plans = [ r | (_, Right r) <- perClause ]
        in case problems of
             why : _ -> [] <$ refuse d why
             []      -> build d plans

  shapeProblem d
    | d.rpRecursion /= RNonRecursive = Just "it is recursive"
    | isJust d.rpResult = Just "it returns a value and not a truth value"
    | null d.rpClauses = Just "it has no rules"
    | not (all plainHead d.rpClauses) =
        Just "a rule of it has something other than distinct variables as its arguments"
    | otherwise = Nothing
  plainHead cl =
    let ids = [ v.rvId | RTVar v <- cl.rcHead ]
    in length ids == length cl.rcHead && length (nubOrd ids) == length ids

  -- A refusal says how the decision came to need a complement: a rule negates
  -- it, or a decision whose complement is needed calls it. It names the rule
  -- that negates, so the author knows which one to restate.
  refuse d why = do
    st <- get
    let nameOf n = maybe "?" (.rpName.rnBase) (Map.lookup n preds)
        quoted ts = Text.intercalate ", " [ "`" <> t <> "`" | t <- nubOrd ts ]
        -- (how the decision is reached, the decision some rule negates, the rules that negate it)
        reached seen n = case Map.findWithDefault [] n negators of
          cs@(_ : _) -> ("is negated (in " <> quoted cs <> ")", n, cs)
          [] -> case [ c | c <- Map.findWithDefault [] n st.dsCalledBy, not (c `Set.member` seen) ] of
            c : _ ->
              let (how, root, cs) = reached (Set.insert n seen) c
              in ("is called by `" <> nameOf c <> "`, which " <> how, root, cs)
            [] -> ("is negated", n, [])
        (how0, root0, callers0) = reached Set.empty d.rpName.rnUnique
        base = d.rpName.rnBase
        advice
          | collectedInputsFragment `Text.isInfixOf` why =
              "Writing the condition another way does not remove this: a total over a list \
              \collected from input fields is short without saying so whether or not a NOT \
              \is in front of it, and the export does not yet refuse the form without one"
          | otherwise =
              "Restate " <> quoted callers0 <> " so that it does not negate `" <> nameOf root0
                <> "`, or write the negated condition out in the rule that needs it"
        err = blawxErr base d.rpProv.rpvRange
          (LEUnsupported "negated decision with no complement built (Blawx)")
          ( "`" <> base <> "` " <> how0
              <> ". The export writes a negated decision as its classical complement, worked \
                 \out from the decision's own rules so that an unanswered input gives no \
                 \model, and it does not build one for `" <> base <> "`, because "
              <> why <> ". It does not write negation as failure instead. " <> advice )
    put st { dsErrs = err : st.dsErrs }

  -- Write the rules of -d, given for each clause its dual bodies and the
  -- decisions those bodies need negated in turn. Returns the decisions that
  -- are still needed once the rules are written.
  build d plans
    | any null bodies = [] <$ record d []   -- some clause cannot fail: -d never holds
    | otherwise = case (d.rpClauses, bodies) of
        ([cl], [bs]) -> needs <$ record d [ ruleOf cl b | b <- bs ]
        (cl1 : _, _) -> do
          let heads1 = cl1.rcHead
          parts <- forM (zip3 [1 :: Int ..] d.rpClauses bodies) $ \(i, cl, bs) ->
            case bs of
              [b] -> inlineBody i cl heads1 b
              _   -> (: []) <$> auxCall d i cl heads1 bs
          needs <$ record d [ ruleOf cl1 (concat parts) ]
        ([], _) -> pure []
   where
    bodies = map fst plans
    needs = concatMap snd plans
  ruleOf cl b = MkRClause
    { rcHead = cl.rcHead, rcBody = b, rcGuardPrefix = 0, rcProv = cl.rcProv }
  record d rs = modify' $ \st -> st { dsRules = Map.insert d.rpName.rnUnique rs st.dsRules }

  -- Clause 1 keeps its own variables; a later clause is renamed onto clause
  -- 1's head variables, with fresh names for its own, so that the conjunction
  -- of several clauses in one rule cannot share a variable by accident.
  inlineBody i cl heads1 b
    | i == 1 = pure b
    | otherwise = do
        let headMap = [ (hv.rvId, h1) | (RTVar hv, RTVar h1) <- zip cl.rcHead heads1 ]
            headIds = map fst headMap
            locals = nubOrdOn (.rvId)
              [ v | v <- concatMap goalVars b, v.rvId `notElem` headIds ]
        fresh <- forM locals $ \v -> do
          st <- get
          put st { dsNext = st.dsNext + 1 }
          pure (v.rvId, MkRVar { rvId = st.dsNext, rvHint = v.rvHint })
        let m = Map.fromList (headMap <> fresh)
        pure (map (substGoal m) b)

  -- A clause that fails in more than one way becomes a predicate of its own:
  -- one rule per way, over the clause's own head, called with the head of -d.
  auxCall d i cl heads1 bs = do
    st <- get
    let u = MkUnique
              { sort = 'd'   -- 'd' for dual; 'b' is the findall generators', 'x' the middle-end's
              , unique = st.dsFresh
              , moduleUri = d.rpProv.rpvUnique.moduleUri
              }
        base = d.rpName.rnBase <> " clause " <> Text.textShow i <> " fails"
        nm = MkRName { rnText = base, rnBase = base, rnUnique = u }
        aux = MkRPred
          { rpName      = nm
          , rpKind      = RAuxiliary
          , rpParams    = d.rpParams
          , rpResult    = Nothing
          , rpRecursion = RNonRecursive
          , rpClauses   = [ ruleOf cl b | b <- bs ]
          , rpExported  = False
          , rpDesc      = Nothing
          , rpNlg       = Nothing
          , rpRef       = Nothing
          , rpProv      = MkRProv { rpvUnique = u, rpvRange = cl.rcProv.rpvRange }
          }
    put st
      { dsFresh = st.dsFresh + 1
      , dsAux   = aux : st.dsAux
      , dsDeps  = MkRDepEdge { redFrom = d.rpName, redTo = nm, redSign = RPositive } : st.dsDeps
      }
    pure (RCall nm heads1)

data DualSt = MkDualSt
  { dsNext  :: !Int                       -- ^ next fresh variable id
  , dsFresh :: !Int                       -- ^ next ordinal for a minted predicate
  , dsDone  :: !(Set Unique)
  , dsAux   :: ![RPred]                   -- ^ minted predicates, newest first
  , dsDeps  :: ![RDepEdge]                -- ^ newest first
  , dsRules :: !(Map Unique [RClause])    -- ^ the rules of -d, per decision
  , dsErrs  :: ![LowerError]              -- ^ newest first
  , dsCalledBy :: !(Map Unique [Unique])
    -- ^ for a decision whose complement a plan needed, the decisions whose
    -- plans needed it, in the order they did; 'refuse' follows it up to a rule
    -- that negates something, so the message can name one
  }

-- | The predicates a goal list negates, looking inside collected searches.
notCalled :: [RGoal] -> [RName]
notCalled = concatMap $ \case
  RNotCall n _      -> [n]
  RFindAll _ body _ -> notCalled body
  _                 -> []

-- | Does a goal read a stored field or an assumed input, directly or through a
-- predicate known to ('acc')?
readsInputGoal :: Env -> Set Unique -> RGoal -> Bool
readsInputGoal env acc = \case
  RProj {}          -> True
  RCall n _         -> readsPred n
  RNotCall n _      -> readsPred n
  RFindAll _ body _ -> any (readsInputGoal env acc) body
  _                 -> False
 where
  readsPred n =
    Map.lookup n.rnUnique env.envPredKind == Just RInput || n.rnUnique `Set.member` acc

-- | The predicates whose answer depends, directly or through the predicates
-- they call, on a stored field or an assumed input.
inputReaders :: Env -> RelProgram -> Set Unique
inputReaders env prog = grow Set.empty
 where
  grow acc =
    let acc' = Set.union acc $ Set.fromList
          [ p.rpName.rnUnique
          | p <- prog.rpgPreds
          , any (any (readsInputGoal env acc) . (.rcBody)) p.rpClauses
          ]
    in if acc' == acc then acc else grow acc'

-- | The predicates that collect a list ('RFindAll') out of goals that read an
-- input, directly or through the predicates they call. A list built from
-- partial answers is short without saying so, which is the failure the dual is
-- there to remove, so a decision that depends on one has no complement.
openCollectors :: Env -> RelProgram -> Set Unique -> Set Unique
openCollectors env prog readers = grow Set.empty
 where
  grow acc =
    let acc' = Set.union acc $ Set.fromList
          [ p.rpName.rnUnique
          | p <- prog.rpgPreds
          , any (any (collects acc) . (.rcBody)) p.rpClauses
          ]
    in if acc' == acc then acc else grow acc'
  collects acc = \case
    RFindAll _ body _ -> any (readsInputGoal env readers) body || any (collects acc) body
    RCall n _         -> n.rnUnique `Set.member` acc
    RNotCall n _      -> n.rnUnique `Set.member` acc
    _                 -> False

-- | The ways one clause of a decision can fail, as rule bodies: for each test
-- goal, the goals before it followed by its complement. Also the decisions
-- whose own negation those bodies call for. 'Left' names, in the author's
-- terms, the goal that has no complement.
--
-- Bound-before-use is the middle-end's invariant, so a variable is bound when a
-- head parameter or an earlier goal gave it a value; a test over a variable that
-- is not bound would be an existential choice, and its complement would be
-- \"for every\".
dualBodies :: Env -> Set Unique -> Set Unique -> RClause -> Either Text ([[RGoal]], [Unique])
dualBodies env readers collectors cl = walk headIds [] cl.rcBody
 where
  headIds = Set.fromList [ v.rvId | RTVar v <- cl.rcHead ]

  boolPred n = Map.lookup n.rnUnique env.envPredResult == Just Nothing
  valuePred n = case Map.lookup n.rnUnique env.envPredResult of
    Just (Just _) -> True
    _             -> False
  isInput n = Map.lookup n.rnUnique env.envPredKind == Just RInput

  stranded bound ts = [ v | t <- ts, v <- termVars t, not (v.rvId `Set.member` bound) ]

  strandedMsg :: Text -> [RVar] -> Either Text a
  strandedMsg what (v : _) =
    Left ( "it " <> what <> " over `" <> v.rvHint <> "`, which no field or call of the \
           \rule fixes (an existential choice, whose complement would be \"for every\")" )
  strandedMsg _ [] = Left "internal: no stranded variable"

  -- a test goal: its complement closes one body, the goal itself joins the prefix
  test bound prefix g dual needs rest = do
    (more, ns) <- walk bound (prefix <> [g]) rest
    pure ((prefix <> [dual]) : more, needs <> ns)

  -- a producer: positive, in the prefix, makes its output variable available
  producer bound' prefix g rest = walk bound' (prefix <> [g]) rest

  walk _ _ [] = Right ([], [])
  walk bound prefix (g : rest) = case g of
    RProj subj f v
      | Just RSBool <- Map.lookup f.rnUnique env.envFieldSort -> case (stranded bound [subj], rest) of
          ([], u@(RUnify v' (RTBool b)) : rest') | v' == v -> do
            (more, ns) <- walk (Set.insert v.rvId bound) (prefix <> [g, u]) rest'
            pure ((prefix <> [g, RUnify v (RTBool (not b))]) : more, ns)
          (vs@(_ : _), _) -> strandedMsg "reads a field" vs
          _ -> Left ( "it reads the boolean field `" <> f.rnBase
                        <> "` without testing it for TRUE or FALSE" )
      | otherwise -> case stranded bound [subj] of
          [] -> producer (Set.insert v.rvId bound) prefix g rest
          vs -> strandedMsg "reads a field" vs
    RCall n _
      | n.rnUnique `Set.member` collectors -> Left (collectorMsg n)
    RNotCall n _
      | n.rnUnique `Set.member` collectors -> Left (collectorMsg n)
    RCall n args
      | boolPred n -> case stranded bound args of
          [] -> test bound prefix g (RNotCall n args) [ n.rnUnique | not (isInput n) ] rest
          vs -> strandedMsg ("calls `" <> n.rnBase <> "`") vs
      | valuePred n, Just (ins, RTVar out) <- unsnoc args ->
          case stranded bound ins of
            [] | not (out.rvId `Set.member` bound) ->
                   producer (Set.insert out.rvId bound) prefix g rest
               | otherwise ->
                   Left ( "it checks the value of `" <> n.rnBase
                            <> "` against something already known" )
            vs -> strandedMsg ("calls `" <> n.rnBase <> "`") vs
      | otherwise -> Left ("it calls `" <> n.rnBase <> "`, which the export cannot place")
    RNotCall n args -> case stranded bound args of
      [] -> test bound prefix g (RCall n args) [] rest
      vs -> strandedMsg ("negates `" <> n.rnBase <> "`") vs
    RUnify v t -> case t of
      RTBool _ -> Left "it tests a bare BOOLEAN value"
      _ | v.rvId `Set.member` bound -> case stranded bound [t] of
            [] -> test bound prefix g (RCmp RNeq (RTVar v) t) [] rest
            vs -> strandedMsg "compares" vs
        | otherwise -> case stranded bound [t] of
            [] -> producer (Set.insert v.rvId bound) prefix g rest
            vs -> strandedMsg "binds" vs
    RMatch v c
      | v.rvId `Set.member` bound -> test bound prefix g (RCmp RNeq (RTVar v) (RTAtom c)) [] rest
      | otherwise -> strandedMsg "matches" [v]
    RCmp op x y -> case stranded bound [x, y] of
      [] -> test bound prefix g (RCmp (complementCmp op) x y) [] rest
      vs -> strandedMsg "compares" vs
    REval v _
      | v.rvId `Set.member` bound -> Left "it checks an arithmetic result against something already known"
      | otherwise -> producer (Set.insert v.rvId bound) prefix g rest
    RFindAll _ body out
      | any (readsInputGoal env readers) body ->
          Left ( "it " <> collectedInputsFragment <> ", and a list built \
                 \from partial answers is short without saying so" )
      | otherwise -> producer (Set.insert out.rvId bound) prefix g rest
    RAggregate _ _ out -> producer (Set.insert out.rvId bound) prefix g rest

  collectorMsg n =
    "it depends on `" <> n.rnBase <> "`, which " <> collectedInputsFragment
      <> ", and a list built from partial answers is short without saying so"

-- | What a refusal says of a list collected from input fields; 'dualise' tells
-- this refusal from the others by it, because the usual advice (write the
-- condition another way) does not help here.
collectedInputsFragment :: Text
collectedInputsFragment = "collects a list from fields that are inputs"

-- | Rename the variables of a goal. Variables not in the map are kept.
substGoal :: Map Int RVar -> RGoal -> RGoal
substGoal m = \case
  RCall n ts        -> RCall n (map st ts)
  RNotCall n ts     -> RNotCall n (map st ts)
  RProj s f v       -> RProj (st s) f (sv v)
  RUnify v t        -> RUnify (sv v) (st t)
  RMatch v c        -> RMatch (sv v) c
  RCmp op x y       -> RCmp op (st x) (st y)
  REval v e         -> REval (sv v) (sa e)
  RFindAll t body o -> RFindAll (sv t) (map (substGoal m) body) (sv o)
  RAggregate op l o -> RAggregate op (sv l) (sv o)
 where
  sv v = Map.findWithDefault v v.rvId m
  st = \case
    RTVar v    -> RTVar (sv v)
    RTCons h t -> RTCons (st h) (st t)
    t          -> t
  sa = \case
    RANum q     -> RANum q
    RAVar v     -> RAVar (sv v)
    RANeg e     -> RANeg (sa e)
    RABin o l r -> RABin o (sa l) (sa r)

-- ---------------------------------------------------------------------------
-- Classification and declarations
-- ---------------------------------------------------------------------------

-- | What a predicate is, in Blawx's ontology.
data PredClass
  = PCAttrBool !RName          -- ^ unary attribute of the category
  | PCAttrValue !RName !BValueType
  | PCRelationship ![BValueType]
  | PCUndeclared               -- ^ arity ≤ 2, not attribute-shaped: rules only

-- | __A @STRING@ sort is refused wherever it occurs in a lowered predicate's
-- signature — parameter or result — and that includes the rules-only band.__
-- (The third position, a record FIELD, reaches 'blawxValueType' from
-- 'fieldAttribute' instead and was never at risk.)
--
-- The obvious place to put the check is 'valueType', and that is where it
-- lives; but 'valueType' is only reached from the two arms that build a
-- /declaration block/ (the attribute arm and the arity-3-and-up relationship
-- arm). A predicate of total arity ≤ 2 that is not attribute-shaped falls
-- through to 'PCUndeclared' and gets no declaration block at all, so before
-- 2026-09-02 a two-place derived predicate with a @STRING@ parameter emitted
-- cleanly — measured, exit 0, @S = zebra.@ in the s(CASP) — while the
-- three-place spelling of the same predicate was refused. The fixture for that
-- hole is @jl4/examples/blawx/not-ok/string-param.l4@.
--
-- This pre-pass closes it by running the sorts that are @RSString@ through
-- 'valueType' first, so the refusal is the same named diagnostic
-- ("STRING-sorted field or argument (Blawx)") in all three positions. When
-- there is no @STRING@ in the signature the list is empty and @collectE@ is
-- @Right []@, so nothing else changes.
classifyPred :: Env -> RPred -> Either [LowerError] PredClass
classifyPred env p = refuseStrings *> classify
 where
  refuseStrings = void $ collectE
    [ valueType env p s | s@RSString <- p.rpParams <> maybeToList p.rpResult ]

  classify = case (p.rpParams, p.rpResult) of
    ([s], Nothing) | Just cat <- categoryOf s -> Right (PCAttrBool cat)
    ([s], Just res) | Just cat <- categoryOf s ->
      PCAttrValue cat <$> valueType env p res
    (params, res)
      | arity > 10 ->
          Left [ blawxErr p.rpName.rnBase p.rpProv.rpvRange LEArity
                   ( "`" <> p.rpName.rnBase <> "` needs a Blawx relationship of arity "
                       <> Text.textShow arity <> ", above the block ceiling of 10" ) ]
      | arity >= 3 ->
          PCRelationship <$> collectE (map (valueType env p) (params <> maybeToList res))
      | otherwise -> Right PCUndeclared
     where
      arity = length params + maybe 0 (const 1) res

-- | The category a sort names, if it names one. Blawx's ontology is
-- category-centric: a declaration block hangs off a subject, and a sort that is
-- not a category cannot be one. 'RSRecord' covers both a declared record and an
-- @ASSUME@d type ("L4.Relational.IR"), which is exactly the collapse this leg
-- wants — the two produce the same category block.
categoryOf :: RSort -> Maybe RName
categoryOf = \case
  RSRecord r -> Just r
  RSEnum r   -> Just r
  _          -> Nothing

-- | An attribute/relationship argument's declared Blawx value type.
valueType :: Env -> RPred -> RSort -> Either [LowerError] BValueType
valueType env p = blawxValueType env p.rpName.rnBase p.rpProv.rpvRange

-- | Sort → Blawx value type, with the three named rejections: strings (no
-- attribute value type exists — see the 'RSString' arm), dates (v1, by name —
-- see the module header) and everything else the ontology cannot declare.
blawxValueType :: Env -> Text -> Maybe SrcRange -> RSort -> Either [LowerError] BValueType
blawxValueType env who rng = \case
  RSBool     -> Right BVBoolean
  RSNum      -> Right BVNumber
  RSEnum e   -> BVCategory <$> atomOf env e
  RSRecord r -> BVCategory <$> atomOf env r
  RSList _   -> Right BVList
  -- __Blawx v1.6 has no string attribute value type__, and this is a
  -- measurement, not an inference: the declaration block's type dropdown is
  -- literally @[["true / false","boolean"], ["number","number"],
  -- ["date","date"], ["time","time"], ["datetime","datetime"],
  -- ["duration","duration"], ['list','list']]@
  -- (@blawx-blocks.js:5376@), and the list it is re-populated from at runtime
  -- is that same set of datatypes concatenated with the declared categories
  -- (@blawx-blocks.js:5577-5583@). @scasp_generator.js@ has no per-type branch
  -- to add one either: its attribute arm splits only on @boolean@ vs
  -- not-boolean and otherwise passes the dropdown value straight through into
  -- @blawx_attribute(Cat,Name,Type)@ (@scasp_generator.js:927-1010@).
  --
  -- So the refusal is total for a string-sorted FIELD, parameter or result,
  -- and the message says what to write instead. It is total only because
  -- 'classifyPred' runs a @STRING@ pre-pass through here before classifying:
  -- reaching this arm from the declaration-building arms alone would leave the
  -- rules-only band ('PCUndeclared') open, which is exactly the hole
  -- @not-ok/string-param.l4@ pins. String /literals/ in a rule body are
  -- unaffected — they mangle to atoms through 'stringAtomTable' and are usable
  -- for equality (BLAWX-EXPORT-SPEC §4.7).
  RSString ->
    Left [ blawxErr who rng
             (LEUnsupported "STRING-sorted field or argument (Blawx)")
             ( "`" <> who <> "` has a STRING-sorted field, parameter or \
               \result, and Blawx's ontology has no string attribute type — a \
               \declaration block offers boolean, number, date, time, \
               \datetime, duration, list and the declared \
               \categories, and nothing else. Use an enum \
               \(DECLARE ... IS ONE OF ...) for a fixed vocabulary, or a \
               \category for identity. String literals inside a rule body are \
               \fine; it is the typed field that has nowhere to go" ) ]
  RSOpaque t | t `elem` (["DATE", "TIME", "DATETIME", "DURATION"] :: [Text]) ->
    Left [ blawxErr who rng
             (LEUnsupported "dates (Blawx v1)")
             ( "`" <> who <> "` involves the sort " <> t
                 <> "; date/time values are rejected in Blawx v1 — \
                   \specs/todo/DATE-LIBRARY-SPEC.md (R-D1/R-D4) records the \
                   \eventual convention (functor-wrapped integer POSIX \
                   \seconds, UTC midnight)" ) ]
  s ->
    Left [ blawxErr who rng
             (LEUnsupported "sort with no Blawx value type")
             ( "`" <> who <> "` involves the sort "
                 <> Text.textShow s <> ", which Blawx's ontology cannot declare" ) ]

-- | The @root_section@ declaration stack, in the order of
-- @p1-design/emit-plan.md@ §11: categories (records, then @ASSUME@d types, then
-- enums), field attributes, @ASSUME@d-input attributes, decision attributes,
-- relationships.
--
-- __The two kinds of 'RInput' are declared from different places, and that is
-- why the filter is a membership test rather than a kind test.__ A
-- field-derived input already has its block from 'fieldAttribute' (built from
-- the record, which is where the field's owning category is written down), so
-- putting it through 'classifyPred' as well would declare it twice. An
-- @ASSUME@-derived input has no field twin and nothing else to build a block
-- from, so it goes through the classifier like any other predicate — and gets
-- the /same/ 'attributeBlock', which is what makes an @ASSUME@d boolean and a
-- boolean field emit byte-identical @blawx_attribute@, @*_nlg@ and
-- @:- dynamic@ lines. An input predicate shares its field's 'Unique' when it
-- has one ('mangleAll'), so the test is exact.
declarations :: Env -> RelProgram -> Either [LowerError] [BBlock]
declarations env prog = do
  cats <- collectE $
    [ categoryBlock r.rrName r.rrProv | r <- prog.rpgRecords ]
      <> [ categoryBlock a.raName a.raProv | a <- prog.rpgAbstract ]
      <> [ categoryBlock e.reName e.reProv | e <- prog.rpgEnums ]
  fieldAttrs <- collectE
    [ fieldAttribute r f | r <- prog.rpgRecords, f <- r.rrFields ]
  classified <- collectE
    [ (p,) <$> classifyPred env p
    | p <- prog.rpgPreds
    , not (isFieldInput env p)
    , not (p.rpName.rnUnique `Set.member` env.envDualAux)
    ]
  let (inputCls, computedCls) = partition (\(p, _) -> p.rpKind == RInput) classified
  -- An input that 'classifyPred' cannot place has no Blawx image at all: no
  -- declaration block, no attribute selector, and no block in
  -- 'L4.Blawx.EmitXml' it could be stated with, which is the R12 blank-row loss
  -- the fixpoint harness fails on.
  --
  -- __The refused band is total arity ≤ 2 that is not attribute-shaped, and
  -- nothing else.__ Blawx hangs a declaration block off a subject, so at that
  -- end the ontology is category-centric: arity 0 (a bare proposition), a
  -- non-category arity 1, and every arity 2 other than @(category) -> value@
  -- land in 'PCUndeclared'. From total arity 3 up the input is declared as a
  -- /relationship/ instead, whose arguments 'valueType' types individually and
  -- does NOT require to be categories — so an @ASSUME@ over two @NUMBER@s
  -- returning a @NUMBER@ is accepted here. The condition is therefore a floor
  -- with a hole in it, not a blanket "first parameter must be a category"; the
  -- message below and BLAWX-EXPORT-SPEC §6.1 both say so explicitly, because an
  -- earlier wording of each claimed the blanket rule and contradicted the code.
  --
  -- Refused HERE and not in the middle end on purpose: `RInput/0` is a
  -- perfectly good relational predicate that a swipl or Logical English leg can
  -- emit, and narrowing the shared layer to fit one target's block palette is
  -- the inversion of #258 §2.5's division of labour.
  case [ blawxErr p.rpName.rnBase p.rpProv.rpvRange
           (LEUnsupported "input predicate with no category subject (Blawx)")
           ( "`" <> p.rpName.rnBase <> "` is an input of total arity "
               <> Text.textShow (length p.rpParams + maybe 0 (const 1) p.rpResult)
               <> ", which Blawx has no declaration block for. At total arity 2 \
                 \or below an input must be ATTRIBUTE-shaped — exactly one \
                 \parameter, category-sorted (an ASSUMEd TYPE, a record or an \
                 \enum), plus at most a result — because a fact is stated in \
                 \Blawx by hanging an attribute off its subject. Relationship \
                 \blocks, whose arguments need not be categories, start at \
                 \total arity 3" )
       | (p, PCUndeclared) <- inputCls
       ] of
    []   -> Right ()
    errs -> Left errs
  inputAttrs <- collectE
    [ predAttribute p cat vt
    | (p, cls) <- inputCls
    , Just (cat, vt) <- [attrOf cls]
    ]
  declAttrs <- collectE
    [ predAttribute p cat vt
    | (p, cls) <- computedCls
    , Just (cat, vt) <- [attrOf cls]
    ]
  rels <- collectE
    [ relationship p vts | (p, PCRelationship vts) <- classified ]
  pure (cats <> fieldAttrs <> inputAttrs <> declAttrs <> rels)
 where
  attrOf = \case
    PCAttrBool cat     -> Just (cat, BVBoolean)
    PCAttrValue cat vt -> Just (cat, vt)
    _                  -> Nothing
  categoryBlock rn prov = do
    n <- atomOf env rn
    pure $ BDeclareCategory MkBCategoryDecl
      { bcName    = n
      , bcPrefix  = ""
      , bcPostfix = isATxt (bNameText n)
      , bcProv    = Just (rn.rnUnique, prov.rpvRange)
      }
  fieldAttribute r f = do
    cat   <- atomOf env r.rrName
    n     <- atomOf env f.rfName
    vt    <- valueTypeField f
    slots <- attrNlg f.rfName.rnBase Nothing n vt f.rfNlg
    pure (attributeBlock cat n vt slots (f.rfName.rnUnique, Nothing))
  -- fields have no RPred to blame, so they name themselves
  valueTypeField f = blawxValueType env f.rfName.rnBase Nothing f.rfSort
  predAttribute p cat vt = do
    catAtom <- atomOf env cat
    n       <- atomOf env p.rpName
    slots   <- attrNlg p.rpName.rnBase p.rpProv.rpvRange n vt p.rpNlg
    pure (attributeBlock catAtom n vt slots (p.rpName.rnUnique, p.rpProv.rpvRange))
  -- An attribute's three NLG slots: the author's @\@nlg@ decomposed, else
  -- synthesised from the mangled atom ('defaultInfix' for the value arm).
  attrNlg who rng n vt = \case
    Nothing -> Right defaults
    Just sentence -> do
      cs <- nlgChunks who rng (case vt of BVBoolean -> ["X"]; _ -> ["X", "Y"]) sentence
      pure $ case cs of
        [pre, post]      -> (pre, "", post)
        [pre, inf, post] -> (pre, inf, post)
        -- unreachable: 'nlgChunks' has already fixed the length at 2 or 3.
        _                -> defaults
   where
    defaults = case vt of
      BVBoolean -> ("", "", prettyAtom (bNameText n))
      _         -> ("", defaultInfix (bNameText n), "")
  attributeBlock cat n vt (pre, inf, post) prov =
    BDeclareAttribute MkBAttributeDecl
      { baCategory = cat
      , baName     = n
      , baType     = vt
      , baOrder    = BOrderOV
      , baPrefix   = pre
      , baInfix    = inf   -- rendered @not_applicable@ by the emitter when boolean
      , baPostfix  = post
      , baProv     = Just prov
      }
  relationship p vts = do
    n            <- atomOf env p.rpName
    (pres, post) <- case p.rpNlg of
      Nothing -> Right (defaultPrefixes, defaultPostfix n)
      Just sentence -> do
        cs <- nlgChunks p.rpName.rnBase p.rpProv.rpvRange
                (take (length vts) relationshipVars) sentence
        pure $ case splitAt (length cs - 1) cs of
          (initCs, [lastC]) -> (initCs, lastC)
          -- unreachable: 'nlgChunks' fixed the length at @length vts + 1@ ≥ 2.
          _                 -> (defaultPrefixes, defaultPostfix n)
    pure $ BDeclareRelationship MkBRelationshipDecl
      { brName     = n
      , brTypes    = vts
      , brPrefixes = pres
      , brPostfix  = post
      , brProv     = Just (p.rpName.rnUnique, p.rpProv.rpvRange)
      }
   where
    defaultPrefixes = "" : replicate (length vts - 1) "and"
    defaultPostfix nm = "are related as " <> prettyAtom (bNameText nm)

-- | Whether an 'RInput' predicate came from a stored record field (as opposed
-- to a top-level @ASSUME@). The join is the 'Unique': an input predicate built
-- from a field carries that field's identity, which is why it also carries the
-- field's atom ('mangleAll').
isFieldInput :: Env -> RPred -> Bool
isFieldInput env p = p.rpKind == RInput && Map.member p.rpName.rnUnique env.envFieldCat

prettyAtom :: Text -> Text
prettyAtom = Text.replace "_" " "

-- | The default infix of a value-typed attribute's NLG: @has \<name\> of@,
-- unconditionally.
--
-- __There is no verb heuristic (BLAWX-EXPORT-SPEC §11 W4, 2026-09-02).__ One
-- was built earlier that day: an object-valued attribute whose mangled name was
-- a single @s@-final word became the infix itself, so @beats@ declared
-- @\@(X) beats \@(Y)@ — byte-for-byte Jason Morris's own
-- @blawx_attribute_nlg(beats,ov,\"\",\"beats\",\"\")@. It was removed the same
-- day because it over-fires on the regular plural noun, which is the shape
-- legal drafting supplies most: measured on a nine-field scratch module, it
-- fired on eight of nine fields — @heirs@, @premises@, @news@, @shares@,
-- @proceeds@, @damages@, @goods@, @securities@ all became infixes
-- (@\@(X) heirs \@(Y)@), and only @owner@ kept the default. The @-ss@\/@-us@
-- \/@-is@\/@-as@\/@-os@ exclusion list did not touch any of them.
--
-- The override is @\@nlg@ ('nlgChunks'), which is what @rps.l4@ now uses for
-- @throws@ and @beats@ — an author who wants the verb reading writes it, and
-- nothing has to guess.
defaultInfix :: Text -> Text
defaultInfix atom = "has " <> prettyAtom atom <> " of"

-- | The relationship block's canonical NLG variables (@\@(A)@…@\@(J)@),
-- matching @L4.Blawx.Emit.relationshipVariant@\'s argument letters.
relationshipVars :: [Text]
relationshipVars = ["A", "B", "C", "D", "E", "F", "G", "H", "I", "J"]

-- | One slot of an @\@nlg@ sentence, and which of the two spellings wrote it.
--
-- __Why two spellings.__ A slot the author /can/ name is written as an
-- ordinary L4 parameter reference and reaches here as @%name%@ (see
-- @L4.Relational.Lower.linearNlg@, whose delimiters exist for this). A slot
-- with no L4 binder to reference cannot be: a record field has no binders at
-- all for either its subject or its value, and an attribute-shaped @DECIDE@\'s
-- value is its @GIVETH@, which L4 grammar leaves unnamed. Those are written in
-- Blawx\'s own placeholder spelling, @\@(X)@ \/ @\@(Y)@ for a category or
-- attribute and @\@(A)@… for a relationship — the spelling the target already
-- prints in every @#pred@ line, so an author reading the emitted s(CASP) sees
-- the same characters they wrote.
--
-- The flag is what lets 'nlgChunks' check the @\@(V)@ spelling against the
-- block\'s canonical variable order (catching a sentence that puts the value
-- before the subject) while leaving a @%name%@ slot unchecked, since its name
-- is the author\'s parameter and carries no positional claim.
data NlgSlot = MkNlgSlot
  { nsName       :: !Text
  , nsBlawxStyle :: !Bool
  }

-- | Split a linearised @\@nlg@ sentence into its literal chunks and its slots.
-- @n@ slots yield @n+1@ chunks, some possibly empty. An unterminated @\@(@ or
-- an odd @%@ is not a slot; it stays literal text and is caught downstream by
-- the arity check in 'nlgChunks', which is the loud place to report it.
--
-- __A @%@ opens a slot only when it delimits a name__ (BLAWX-EXPORT-SPEC §11
-- W4, 2026-09-02). @L4.Relational.Lower.linearNlg@ writes @%@ around one thing
-- only — a parameter\'s raw name — so an interior that is not name-shaped
-- ('slotNameShaped') is prose, and the @%@ stays a literal percent sign.
-- Without that test a percentage in prose paired with the next percentage into
-- a phantom slot, and when the phantoms happened to match the block\'s arity
-- the sentence was silently mis-cut: @\@nlg 5% a 10% b 15% c 20%@ on a
-- two-argument attribute emitted
-- @blawx_attribute_nlg(tier,ov,\"5\",\"b 15\",\"\")@ and exited 0 (measured
-- 2026-09-02). It is now refused by the arity check — 0 slots, block has 2 —
-- while @\@nlg %p% pays 5% of @(Y)@ keeps its two real slots and its literal
-- percent sign.
scanNlg :: Text -> ([Text], [NlgSlot])
scanNlg = go []
 where
  go acc t = case Text.uncons t of
    Nothing -> ([lit acc], [])
    Just ('@', rest)
      | Just inner <- Text.stripPrefix "(" rest
      , let (nm, rest') = Text.breakOn ")" inner
      , not (Text.null rest') -> split acc (MkNlgSlot nm True) (Text.drop 1 rest')
    Just ('%', rest)
      | let (nm, rest') = Text.breakOn "%" rest
      , not (Text.null rest')
      , slotNameShaped nm -> split acc (MkNlgSlot nm False) (Text.drop 1 rest')
    Just (c, rest) -> go (c : acc) rest
  split acc sl rest = let (cs, sls) = go [] rest in (lit acc : cs, sl : sls)
  lit = Text.pack . reverse

-- | Whether the text between a pair of @%@ is shaped like the L4 name that
-- @L4.Relational.Lower.linearNlg@ puts there: a letter or @_@ first, a letter,
-- digit or @\'@ last, and nothing but letters, digits, @_@, @-@, @\'@ and the
-- interior spaces of a backticked multi-word name in between. Prose fragments
-- caught between two percentages fail it on their leading space or digit
-- (@\" a 10\"@, @\"-60\"@), which is the point.
slotNameShaped :: Text -> Bool
slotNameShaped nm = case (Text.uncons nm, Text.unsnoc nm) of
  (Just (c, _), Just (_, l)) ->
       (isAlpha c || c == '_')
    && (isAlphaNum l || l == '\'')
    && Text.all nameChar nm
  _ -> False
 where
  nameChar ch = isAlphaNum ch || ch `elem` ("_-' " :: String)

-- | Decompose an @\@nlg@ sentence into the NLG slots a declaration block
-- stores, or refuse with named diagnostics.
--
-- Blawx stores NLG as slot text around fixed argument placeholders, never as a
-- sentence, so a sentence that cannot be cut at exactly the block\'s arity has
-- no image at all — refusing is the only honest answer, and it is loud.
-- Three further conditions are the emitter\'s, not Blawx\'s taste:
--
-- * an interior chunk may not be empty, because
--   @L4.Blawx.Emit.attributeVariant@ joins slots with single spaces and an
--   empty middle emits the generator\'s preserved double space, which the R12
--   fixpoint sees as a diff;
-- * a chunk may not contain @\"@, because the @*_nlg@ facts carry slot text
--   unescaped inside a double-quoted Prolog string;
-- * the @\@(V)@ spelling must use the block\'s own variables in order.
nlgChunks
  :: Text            -- ^ what to blame
  -> Maybe SrcRange
  -> [Text]          -- ^ the block\'s canonical slot variables, in order
  -> Text            -- ^ the linearised sentence
  -> Either [LowerError] [Text]
nlgChunks who rng vars sentence
  | null errs = Right chunks
  | otherwise = Left errs
 where
  (rawChunks, slots) = scanNlg sentence
  -- Decode AFTER the scan, never before. 'L4.Relational.Lower.linearNlg'
  -- hands us the annotation text with its escapes intact precisely so that
  -- scanNlg above still sees @10\%and\%20@ rather than @10%and%20@ and does
  -- not cut a phantom slot at @%and%@ ('slotNameShaped' "and" is True).
  -- Once the slots are separated, the literal chunks are output, so the
  -- escape has to come off here or @l4 export blawx@ emits the backslash.
  chunks   = map (Text.strip . unescapeNlgText) rawChunks
  interior = drop 1 (take (max 0 (length chunks - 1)) chunks)
  err = blawxErr who rng (LEUnsupported "@nlg slot structure (Blawx)")
  slotTxt sl = if sl.nsBlawxStyle then "@(" <> sl.nsName <> ")" else "%" <> sl.nsName <> "%"
  wantTxt = Text.intercalate ", " [ "@(" <> v <> ")" | v <- vars ]
  errs =
    if length slots /= length vars
      then
        [ err
            ( "`" <> who <> "`'s @nlg has " <> Text.textShow (length slots)
                <> " slot(s), but its Blawx declaration block has "
                <> Text.textShow (length vars)
                <> ". Write one slot per argument, in the block's order — "
                <> "either a reference to an L4 input (`%p%`) or, where the "
                <> "argument has no L4 input behind it (a record field, or a GIVETH "
                <> "result), Blawx's own placeholder: " <> wantTxt ) ]
      else
        [ err
            ( "`" <> who <> "`'s @nlg writes " <> slotTxt sl
                <> " where its Blawx declaration block's argument "
                <> Text.textShow (i :: Int) <> " is @(" <> v <> ")" )
        | (i, v, sl) <- zip3 [1 ..] vars slots
        , sl.nsBlawxStyle
        , sl.nsName /= v
        ]
          <> [ err
                 ( "`" <> who <> "`'s @nlg leaves no words between two "
                     <> "slots; Blawx joins its NLG slots with single "
                     <> "spaces, so an empty interior slot emits a double "
                     <> "space and breaks the re-save fixpoint" )
             | any Text.null interior
             ]
          <> [ err
                 ( "`" <> who <> "`'s @nlg contains a double quote, which the "
                     <> "*_nlg ontology facts carry unescaped inside a quoted "
                     <> "Prolog string" )
             | any (Text.isInfixOf "\"") chunks
             ]

-- | See the title derivation in 'lowerBlawx': CLEAN requires an
-- uppercase-initial title, or the import view rejects the whole document.
--
-- CLEAN's title grammar also rejects an em\/en dash — measured against the
-- pinned clean-law inside the Blawx container (2026-08-19): a title @Act X — Y@
-- raises @ParseException: found '—'@ in @generate_akn@ during
-- @RuleDoc.save()@, making the import 500; @-@, commas, and parentheses all
-- parse, and body text tolerates em dashes fine. So the TITLE channel maps
-- em\/en dashes to an ASCII hyphen; the L4 source keeps its typography, and
-- @\@desc@\/section prose is untouched.
--
-- __A title that cannot be uppercased at all gets a herald__ (2026-09-02).
-- CLEAN's grammar is @Word(string.ascii_uppercase, printables)@: the first
-- character must be @A@-@Z@, and @toUpper@ cannot make @\'1\'@ one. A module
-- headed @\xa7 \`1988 Housing Act\`@ — or, via the filename fallback, a file
-- called @4act.l4@ — therefore raised
-- @ParseException: Expected W:(A-Z, !-~), found \'4act\' (at char 0)@ in
-- @generate_akn@ and produced a document with NO sections at all, which is
-- strictly worse than the orphaned canvases 'sectionTexts' guards against
-- (measured 2026-09-02 by handing the emitted @rule_text@ to clean-law 0.0.4).
-- So a title whose first character is not an ASCII letter is prefixed with
-- @\"The \"@, on the same principle as the re-casing above: an unimportable
-- title is worse than a heralded one.
capitalizeFirst :: Text -> Text
capitalizeFirst t = case Text.uncons (dashSafe t) of
  Just (c, rest)
    | isAsciiUpper c || isAsciiLower c -> Text.cons (toUpper c) rest
    | otherwise                        -> "The " <> Text.cons c rest
  Nothing -> t
 where
  dashSafe = Text.replace "\x2014" "-" . Text.replace "\x2013" "-"

isATxt :: Text -> Text
isATxt atom =
  let p = prettyAtom atom
      article = case Text.uncons p of
        Just (c, _) | c `elem` ("aeiou" :: String) -> "is an "
        _                                          -> "is a "
  in  article <> p

-- | One membership fact per enum constructor: the enum type is a category and
-- its constructors are its (only) members.
enumConstructorFacts :: Env -> RelProgram -> [BBlock]
enumConstructorFacts env prog =
  [ BFact True catAtom [BTAtom consAtom]
  | e <- prog.rpgEnums
  , Just catAtom <- [Map.lookup e.reName.rnUnique env.envAtoms]
  , c <- e.reCons
  , Just consAtom <- [Map.lookup c.rnUnique env.envAtoms]
  ]

-- ---------------------------------------------------------------------------
-- Sections (R4)
-- ---------------------------------------------------------------------------

-- | The CLEAN section index an author has written at the head of a section's
-- text, and what is left of the text once it is taken off.
--
-- The shape is clean-law 0.0.4's @section_index@ read backwards
-- (@clean\/clean.py:53@ __[E]__, downloaded from PyPI and read 2026-09-02):
-- @number(\"section number\") + Suppress(DOT)@ at the head of a line, whose
-- @generate_section@ then builds the eId as @\"sec_\" + index@ — the /literal/
-- numeral, never the section's position in the document. So a @rule_text@ line
-- reading @\"4. The winner …\"@ yields eId @sec_4@ and workspace
-- @sec_4_section@, which is what makes an author-written number and Blawx's
-- @according_to@ attribution agree.
--
-- Deliberately narrow, because every character of it is load-bearing for a
-- corpus that does /not/ want to pin:
--
-- * the digits must be followed by @.@ and then end-of-text or a space, so
--   @\"1(a): facial hair …\"@ (no dot), @\"43(1)(a): the conduct …\"@ and
--   @\"4, the other seat.\"@ (comma) all decline to pin;
-- * @0@ declines, since clean-law would emit @sec_0@ and no Act has one;
-- * clean-law's optional @insert index@ (@\"2.1.\"@ → @sec_2_1@) is NOT
--   recognised, because 'BSection' numbers an 'Int'; such a text simply does
--   not pin, and R4's flat numbering applies (spec §11 W3(b) leaves
--   sub-provision eIds open).
--
-- __Declining to pin is not by itself safe__, and saying so was a defect in the
-- first cut of this ruling: every one of those spellings still opens on a
-- /digit/, and the flat number is written as @\"1. \"@ in front of it, so
-- clean-law reads our period plus that digit as one @insert_index@ and the
-- document's eIds part company with its workspace names. 'sectionTexts' is what
-- closes that; this recogniser only decides whose the number is.
--
-- Measured 2026-09-02 over the twelve emitting seeds under
-- @jl4\/examples\/blawx@: only @rps.l4@ and @beard.l4@ pin, and every other
-- golden regenerates byte-identically.
pinnedSection :: Text -> Maybe (Int, Text)
pinnedSection t0
  | Text.null digits            = Nothing   -- no leading numeral at all
  | Text.length digits > 6      = Nothing   -- not a section number; guards the fold
  | n < 1                       = Nothing   -- clean-law would emit sec_0
  | Just rest <- afterDot
  , Text.null rest || isSpace (Text.head rest) = Just (n, Text.stripStart rest)
  | otherwise                   = Nothing
 where
  (digits, rest0) = Text.span isDigit (Text.stripStart t0)
  afterDot = Text.stripPrefix "." rest0
  n = digitsToInt digits

-- | The CLEAN section number a /citation/ names at its end: spec §11 W3's
-- second spelling, @\@ref Mortality Act 2026, s 4@.
--
-- Narrow on purpose, and narrowed by the corpus rather than by taste. The two
-- @\@ref@ spellings the seeds actually use must not pin
-- (@grep '\@ref' jl4\/examples\/blawx\/*.l4@, 2026-09-02):
--
-- * @\@ref https:\/\/www.legislation.gov.uk\/ukpga\/2014\/12\/section\/43@ ends in
--   digits but the herald before them is @section\/@, not @, section@ — declines;
-- * @\@ref Anti-social Behaviour, Crime and Policing Act 2014, s.43(1)(b)@ ends
--   in @(b)@, so there are no trailing digits at all — declines, which is the
--   answer we want: @43(1)(b)@ is a sub-provision, and pinning it to @sec_43@
--   would silently anchor the rule one level up from where the author cited it.
--
-- So: a comma, then @s@ \/ @s.@ \/ @sec@ \/ @section@ (any case), then bare
-- digits, then end of text. Unlike 'pinnedSection' the numeral is __not__
-- consumed — it is part of the citation, and a citation that lost its section
-- number would stop being one. It is safe to leave in place because it is at the
-- /end/ of the text, where clean-law's index grammar cannot reach it.
citedSection :: Text -> Maybe Int
citedSection t0
  | Text.null digits       = Nothing
  | Text.length digits > 6 = Nothing
  | n < 1                  = Nothing
  | any (`Text.isSuffixOf` herald) [", s", ", s.", ", sec", ", sec.", ", section"] = Just n
  | otherwise              = Nothing
 where
  t      = Text.stripEnd t0
  digits = Text.takeWhileEnd isDigit t
  herald = Text.toLower (Text.stripEnd (Text.dropEnd (Text.length digits) t))
  n      = digitsToInt digits

-- | @Text.foldl'@ over a digit run known to be at most six characters long, so
-- the accumulator cannot overflow. Shared by both pin recognisers.
digitsToInt :: Text -> Int
digitsToInt = Text.foldl' (\acc c -> acc * 10 + (ord c - ord '0')) 0

-- | One exported decision's place in the Act: its number, the text that will
-- carry it, and whether the number came from an index at the /front/ of that
-- text (which is the case 'sectionTexts' has to police).
data SecAssign = MkSecAssign
  { saPred          :: !RPred
  , saNumber        :: !Int
  , saText          :: !Text  -- ^ the text, with a leading pin already consumed
  , saPinnedByIndex :: !Bool
  }

-- | The CLEAN section number of every exported decision, with its section text
-- stripped of the index that pinned it (R4, spec §11 W3(a)).
--
-- A decision whose text opens with an index ('pinnedSection') is pinned to that
-- number; failing that, one whose text ends in a section citation
-- ('citedSection') is pinned to /that/ number; the rest take the lowest numbers
-- no pin claims, in export order. Two decisions may pin the same number —
-- @rps.l4@ states s.4 once per seat, and @beard.l4@ states s.1's chapeau and its
-- two limbs — and then they share one section: one workspace, one @rule_text@
-- entry, and an @according_to@ naming the same @sec_n_section@, which is what
-- Jason Morris's own @beard_tax.yaml@ does with @sec_1_section@.
--
-- __A module that pins nothing is unchanged__: @claimed@ is empty, so the free
-- numbers are @1, 2, 3, …@ handed out in export order, exactly as the
-- pre-pinning code did.
sectionNumbers :: [(RPred, Text)] -> [SecAssign]
sectionNumbers xs = go free [ (p, t, sectionPin t) | (p, t) <- xs ]
 where
  claimed = Set.fromList [ pinNumber q | (_, t) <- xs, Just q <- [sectionPin t] ]
  free = filter (`Set.notMember` claimed) [1 ..]
  go _ [] = []
  go ns ((p, _, Just (PinIndex n rest)) : more) =
    MkSecAssign { saPred = p, saNumber = n, saText = rest, saPinnedByIndex = True }
      : go ns more
  go ns ((p, t, Just (PinCite n)) : more) =
    MkSecAssign { saPred = p, saNumber = n, saText = t, saPinnedByIndex = False }
      : go ns more
  go (n : ns) ((p, t, Nothing) : more) =
    MkSecAssign { saPred = p, saNumber = n, saText = t, saPinnedByIndex = False }
      : go ns more
  go [] ((p, t, Nothing) : more) =
    MkSecAssign { saPred = p, saNumber = 1, saText = t, saPinnedByIndex = False }
      : go [] more
    -- unreachable: 'free' is infinite

-- | Which pin a section text carries. A leading CLEAN index wins over a
-- trailing citation, because it is the spelling the two seeds use and the only
-- one that consumes its numeral.
data Pin
  = PinIndex !Int !Text  -- ^ the number, and the text with the index taken off
  | PinCite !Int         -- ^ the number; the text keeps its citation intact

pinNumber :: Pin -> Int
pinNumber = \case
  PinIndex n _ -> n
  PinCite n    -> n

sectionPin :: Text -> Maybe Pin
sectionPin t =
  uncurry PinIndex <$> pinnedSection t <|> PinCite <$> citedSection t

-- | Ascending, duplicates removed. (@Base@ re-exports neither @sort@ nor
-- @nub@; a 'Set' round-trip is both.)
sortNub :: Ord a => [a] -> [a]
sortNub = Set.toAscList . Set.fromList

-- | The @rule_text@ body of each numbered section, ascending by number: the
-- texts of the decisions filed under that number, joined in export order.
--
-- __This is where number\/eId AGREEMENT is enforced__ (spec §11 W3, 2026-09-02).
-- @L4.Blawx.Emit.renderRuleText@ writes each section as @\"\<n\>. \<text\>\"@, and
-- clean-law 0.0.4 parses a section index as
-- @number + Optional(insert_index) + DOT@ with
-- @insert_index = Suppress(DOT) + number@ (@clean\/clean.py:53@ __[E]__). Our
-- period is therefore the @DOT@ that /starts/ an insert index, so a section text
-- opening on a digit is absorbed into the index:
--
-- * @1. 0. A human is mortal.@ parses to eId @sec_1_ 0@, not @sec_1@;
-- * @1. 2.1. a sub-provision index.@ parses to @sec_1_ 2_1@;
-- * @1. 1(a): facial hair …@, @1. 43(1)(a): …@ and @1. 4, the other seat.@ do
--   not parse as a section /at all/ — pyparsing's @And@ does not backtrack out
--   of the @Optional@, so the trailing @DOT@ fails and the document has NO
--   sections.
--
-- In every one of those cases the workspaces we name @sec_1_section@ belong to
-- no section of the Act: the canvas is __orphaned__, and nothing in the golden
-- bytes says so, because both halves are ours and each is self-consistent. So:
--
-- * a text that pinned its number by a __leading index__ and still opens on an
--   index is a sub-provision, which §11 W3(b) leaves open — refused by name,
--   never emitted;
-- * any other text opening on a digit is prose that merely starts with a
--   numeral, and is __quoted__ ('guardSectionText'), which both stops the parse
--   absorbing it and tells the reader the numeral is the author's, not ours.
--
-- @etc\/blawx-eid-harness.py@ is the executable form of this invariant.
sectionTexts :: [SecAssign] -> Either [LowerError] [(Int, Text)]
sectionTexts numbered =
  collectE [ body n | n <- sortNub [ a.saNumber | a <- numbered ] ]
 where
  body n
    | a : _ <- mine
    , any (.saPinnedByIndex) mine
    , indexShaped joined =
        Left [ blawxErr a.saPred.rpName.rnBase a.saPred.rpProv.rpvRange
                 (LEUnsupported "sub-provision index (Blawx v1)")
                 ( "section " <> Text.textShow n <> " pins its own number and its text "
                     <> "then opens with a second index (`" <> Text.take 32 joined
                     <> "`); clean-law would read the two as one insert index and name "
                     <> "the canvas after that, orphaning `sec_" <> Text.textShow n
                     <> "_section` — sub-provision anchoring is not in v1 "
                     <> "(BLAWX-EXPORT-SPEC §11 W3(b))" ) ]
    -- The same invariant as the index guard above, reached by a different
    -- road: a character clean-law cannot lex ends its parse of the rule_text,
    -- so every LATER section's canvas is orphaned. 'asciiFold' has already
    -- folded the punctuation legislation actually contains; what is left is
    -- refused rather than shipped, because the damage is invisible in the
    -- emitted bytes (BLAWX-EXPORT-SPEC §8.4, §11 W3).
    | a : _ <- mine
    , bad : _ <- [ c | c <- Text.unpack joined, not (cleanPrintable c) ] =
        Left [ blawxErr a.saPred.rpName.rnBase a.saPred.rpProv.rpvRange
                 (LEUnsupported "non-ASCII section text (Blawx v1)")
                 ( "section " <> Text.textShow n <> "'s text carries "
                     <> codepoint bad <> " (`" <> Text.singleton bad
                     <> "`); clean-law's `legal_text` is built from pyparsing's "
                     <> "`printables`, which is ASCII-only, so its parse of the "
                     <> "rule_text stops there and every later section's canvas is "
                     <> "orphaned — invisible in the emitted bytes. Rewrite the text in "
                     <> "ASCII, or add the character to `asciiFold` if it has a faithful "
                     <> "ASCII reading (BLAWX-EXPORT-SPEC §8.4, §11 W3)" ) ]
    | otherwise = Right (n, guardSectionText joined)
   where
    mine   = [ x | x <- numbered, x.saNumber == n ]
    joined = Text.unwords [ x.saText | x <- mine, not (Text.null x.saText) ]

-- | Does this text open with something clean-law's @section_index@ grammar would
-- read as (the continuation of) an index? Digits, then a period. Deliberately
-- laxer than 'pinnedSection': that recogniser decides whether we /honour/ a
-- number, this one decides whether clean-law would /see/ one, and the second
-- question has to be answered conservatively.
indexShaped :: Text -> Bool
indexShaped t = case Text.span isDigit (Text.stripStart t) of
  (ds, r) -> not (Text.null ds) && "." `Text.isPrefixOf` r

-- | Quote a section text that would otherwise extend the index written in front
-- of it. Only a leading digit can do that (clean-law's @insert_index@ is
-- @DOT + number@ and our separator supplies the @DOT@), so only a leading digit
-- is guarded, and the transformation is idempotent: the guarded text opens on
-- @\"@.
--
-- ASCII @\"@ specifically: it is in pyparsing's @printables@, so clean-law keeps
-- it as ordinary section text; @L4.Blawx.Emit.yamlDoubleQuoted@ escapes it as
-- @\\\"@ so the fixture still loads; and it is the punctuation a reader already
-- reads as \"these are the author\'s words\", which is exactly what it means here.
guardSectionText :: Text -> Text
guardSectionText t
  | Just (c, _) <- Text.uncons t, isDigit c = "\"" <> t <> "\""
  | otherwise = t

-- | Which numbered section each rule-bearing predicate belongs to: each
-- exported decision is given its number by 'sectionNumbers'; a helper
-- (auxiliary or non-exported computed) is filed with the first exported
-- decision that transitively depends on it. benefit.l4's @bonus@ lands in
-- @sec_2@ this way.
sectionAssignment :: RelProgram -> [(RPred, Int)] -> Map Unique Int
sectionAssignment prog exported =
  foldl' claim base exported
 where
  base = Map.fromList [ (p.rpName.rnUnique, i) | (p, i) <- exported ]
  deps = Map.fromListWith (<>)
           [ (e.redFrom.rnUnique, [e.redTo.rnUnique]) | e <- prog.rpgDeps ]
  claim m (p, i) =
    foldl' (\mm u -> Map.insertWith (\_new old -> old) u i mm) m
           (reachable [p.rpName.rnUnique] Set.empty)
  reachable [] _ = []
  reachable (u : us) seen
    | u `Set.member` seen = reachable us seen
    | otherwise = u : reachable (Map.findWithDefault [] u deps <> us) (Set.insert u seen)

-- ---------------------------------------------------------------------------
-- Rules
-- ---------------------------------------------------------------------------

-- | Every clause of every rule-bearing predicate, grouped by section number,
-- in 'rpgPreds' \/ 'rpClauses' order within each section. @dflt@ is the lowest
-- section the module actually has, for a rule-bearing predicate no export
-- reaches; before section numbers could be pinned it was the constant @1@,
-- which a pinned module need not own.
--
-- A decision some rule negates also carries its classical-negative rules
-- (@duals@, from 'dualise'); they follow its positive clauses and are filed
-- under the same section, so the justification a reader opens for @-p@ cites
-- the provision that defines @p@.
ruleBlocks
  :: Env -> Map Unique [RClause] -> RelProgram -> Map Unique Int -> Int
  -> Either [LowerError] (Map Int [BBlock])
ruleBlocks env duals prog secOf dflt = do
  rules <- collectE $ concat
    [ [ fmap (sec,) (convertClause True env p (bSec sec) cl) | cl <- p.rpClauses ]
        <> [ fmap (sec,) (convertClause False env p (bSec sec) cl)
           | cl <- Map.findWithDefault [] p.rpName.rnUnique duals ]
    | p <- prog.rpgPreds
    , not (null p.rpClauses)
    , let sec = Map.findWithDefault dflt p.rpName.rnUnique secOf
    ]
  pure (Map.fromListWith (flip (<>)) [ (sec, [b]) | (sec, b) <- rules ])

-- | Per-clause conversion: name the variables, recover their sorts, prepend
-- the category guards, then map the goals. @sign@ is the sign of the conclusion:
-- 'True' for a decision's own clause, 'False' for one of the classical-negative
-- rules 'dualise' wrote for it. A clause with no conditions at
-- all lowers to a fact block rather than the generator's degenerate
-- @\") :- .\"@ rule — see the module header (stage-C decisions).
convertClause :: Bool -> Env -> RPred -> BSectionRef -> RClause -> Either [LowerError] BBlock
convertClause sign env p sec cl = do
  headAtom <- atomOf env p.rpName
  let names = nameVars (concatMap termVars cl.rcHead <> concatMap goalVars cl.rcBody)
      sorts = varSorts env p cl
      cctx  = MkCCtx { ccFn = p.rpName.rnBase, ccNames = names, ccSorts = sorts }
  headTerms <- collectE (map (convertTerm env cctx) cl.rcHead)
  guards    <- categoryGuards env cctx p cl
  body      <- convertGoals env cctx cl.rcBody
  pure $ case guards <> body of
    [] -> BFact sign headAtom headTerms
    conds -> BAttributedRule MkBRule
      { brSection    = sec
      , brConclusion = MkBConclusion { bcSign = sign, bcPred = headAtom, bcArgs = headTerms }
      , brConditions = conds
      , brDefeasible = False
        -- Mode A has no applicability layer; see IR.brInapplicable
      , brInapplicable = False
      , brProvenance = Just (cl.rcProv.rpvUnique, cl.rcProv.rpvRange)
      }

data CCtx = MkCCtx
  { ccFn    :: !Text
  , ccNames :: !(Map Int Text)
  , ccSorts :: !(Map Int RSort)
  }

-- | @cat(X)@ for each record- or enum-sorted head parameter bound to a
-- variable, in parameter order.
categoryGuards :: Env -> CCtx -> RPred -> RClause -> Either [LowerError] [BGoal]
categoryGuards env cctx p cl = collectE
  [ (\cat -> BGCall True cat [BTVar (bvar cctx v)]) <$> atomOf env rn
  | (RTVar v, s) <- zip cl.rcHead p.rpParams
  , rn <- case s of
      RSRecord r -> [r]
      RSEnum r   -> [r]
      _          -> []
  ]

-- | The goal-by-goal classification table (@p1-design/emit-plan.md@ §4), with
-- the boolean-projection peephole's one-goal lookahead.
convertGoals :: Env -> CCtx -> [RGoal] -> Either [LowerError] [BGoal]
convertGoals env cctx = go
 where
  go [] = Right []
  go (RProj subj f v : rest)
    | Just RSBool <- Map.lookup f.rnUnique env.envFieldSort = case rest of
        (RUnify v' (RTBool b) : rest') | v' == v -> do
          fa <- atomOf env f
          s  <- convertTerm env cctx subj
          (BGCall b fa [s] :) <$> go rest'
        _ ->
          Left [ blawxErr cctx.ccFn Nothing
                   (LEUnsupported "boolean projection (Blawx)")
                   ( "a projection of boolean field `" <> f.rnBase
                       <> "` is not immediately consumed by a TRUE/FALSE test" ) ]
    | otherwise = do
        fa <- atomOf env f
        s  <- convertTerm env cctx subj
        (BGCall True fa [s, BTVar (bvar cctx v)] :) <$> go rest
  go (g : rest) = (<>) <$> one g <*> go rest
  one = \case
    RCall n args -> do
      a  <- atomOf env n
      ts <- collectE (map (convertTerm env cctx) args)
      pure [BGCall True a ts]
    RNotCall n args -> do
      a  <- atomOf env n
      ts <- collectE (map (convertTerm env cctx) args)
      -- R5: an input predicate's absence must fail loudly, so NOT over an input
      -- is classical -p. NOT over a computed or auxiliary decision is -p too,
      -- through the dual 'dualise' wrote from that decision's own rules, which
      -- holds only when the decision is provably false; negation as failure
      -- would also hold when an input it reads is merely unanswered (#1177).
      --
      -- Decided by Claude 2026-12-25, accepted by Meng 2026-12-26: there is no
      -- fallback to @not p@. A decision with no dual is refused by 'dualise'
      -- before this runs, so the last arm is unreachable.
      case Map.lookup n.rnUnique env.envPredKind of
        Just RInput -> pure [BGCall False a ts]
        _ | n.rnUnique `Set.member` env.envDualised -> pure [BGCall False a ts]
          | otherwise ->
              Left [ blawxErr cctx.ccFn Nothing
                       (LEUnsupported "internal: negated decision without a dual")
                       ( "`" <> n.rnBase <> "` is negated here and 'dualise' wrote no \
                         \classical complement for it" ) ]
    RProj _ f _ ->
      -- unreachable: 'go' consumes every RProj before delegating to 'one'
      Left [ blawxErr cctx.ccFn Nothing
               (LEUnsupported "internal: RProj reached the non-projection arm")
               ("projection of `" <> f.rnBase <> "` escaped the classifier's lookahead") ]
    RUnify v t -> case t of
      RTBool _ ->
        -- Reachable exactly when a bare BOOLEAN-typed variable (a plain
        -- BOOLEAN GIVEN parameter — a boolean *field* is consumed by the
        -- projection peephole above, and a boolean-returning call has no
        -- output argument) is tested for TRUE/FALSE. The rejection is
        -- fragment policy: a free-standing boolean has no Blawx term image.
        -- One error per DNF clause that tests the variable is deliberate —
        -- each is a real occurrence site.
        Left [ blawxErr cctx.ccFn Nothing
                 (LEUnsupported "bare BOOLEAN parameter (Blawx)")
                 ( "the BOOLEAN-valued variable `" <> bvarText (bvar cctx v)
                     <> "` has no Blawx image — only unary attributes carry \
                       \truth; model it as a boolean attribute of a category \
                       \(a record field) instead of a bare BOOLEAN parameter" ) ]
      _ -> do
        t' <- convertTerm env cctx t
        pure [BGUnify (BTVar (bvar cctx v)) t']
    RMatch v c -> do
      ca <- atomOf env c
      pure [BGUnify (BTVar (bvar cctx v)) (BTAtom ca)]
    RCmp op x y -> do
      x' <- convertTerm env cctx x
      y' <- convertTerm env cctx y
      let numeric = isNumeric cctx x || isNumeric cctx y
      case op of
        RLt  -> pure [BGCompare BLt  x' y']
        RLeq -> pure [BGCompare BLte x' y']
        RGt  -> pure [BGCompare BGt  x' y']
        RGeq -> pure [BGCompare BGte x' y']
        -- the explicit REq/RNeq dispatch: see the module header
        REq  | numeric -> pure [BGCompare BEq x' y']
        RNeq | numeric -> pure [BGCompare BNeq x' y']
        REq  -> [BGUnify x' y'] <$ recordIdentity env cctx "EQUALS" x y
        RNeq -> [BGDiseq x' y'] <$ recordIdentity env cctx "a disequality" x y
    REval v e -> do
      e' <- convertArith env cctx e
      pure [BGIs (bvar cctx v) e']
    RFindAll tmpl body out -> do
      -- Invariant: bodies reaching this arm are single-goal by construction —
      -- 'factorFindAlls' rewrote every multi-goal search into one call to a
      -- fresh auxiliary predicate before conversion began. The "," join in
      -- the emitter's BGFindall arm is totality, not fidelity (Emit.hs says
      -- the same).
      body' <- convertGoals env cctx body
      pure [BGFindall (bvar cctx tmpl) body' (bvar cctx out)]
    RAggregate op list out ->
      pure [BGAggregate (aggFn op) (bvar cctx list) (bvar cctx out)]
  aggFn = \case
    RSum     -> BSum
    RCount   -> BCount
    RMinimum -> BMin
    RMaximum -> BMax
    RAvg     -> BAverage

convertArith :: Env -> CCtx -> RArith -> Either [LowerError] BArith
convertArith env cctx = \case
  RANum q -> BANum <$> integral cctx.ccFn q
  RAVar v -> Right (BAVar (bvar cctx v))
  RANeg e -> BANeg <$> convertArith env cctx e
  RABin op l r -> case op of
    RMod ->
      Left [ blawxErr cctx.ccFn Nothing
               (LEUnsupported "modulo (Blawx)")
               "Blawx's calculation block has + - * / only; MOD has no image" ]
    _ -> BABin (arithOp op) <$> convertArith env cctx l <*> convertArith env cctx r
 where
  arithOp = \case
    RAdd -> BAdd
    RSub -> BSub
    RMul -> BMul
    RDiv -> BDiv
    RMod -> BDiv  -- unreachable: RMod rejected above

-- | Non-integral literals are rejected while the R7 measurement gate holds
-- (see BLAWX-EXPORT-SPEC §8.8; the measurement is re-run as part of P1).
integral :: Text -> Rational -> Either [LowerError] Rational
integral fn q
  | isIntegralRational q = Right q
  | otherwise =
      Left [ blawxErr fn Nothing
               (LEUnsupported "non-integral numeric literal (R7 gate)")
               "represent money as cents-as-integers, or wait for the R7 ruling" ]

isIntegralRational :: Rational -> Bool
isIntegralRational q = q == fromInteger (round q :: Integer)

convertTerm :: Env -> CCtx -> RTerm -> Either [LowerError] BTerm
convertTerm env cctx = \case
  RTVar v    -> Right (BTVar (bvar cctx v))
  RTNum q    -> BTNum <$> integral cctx.ccFn q
  RTAtom c   -> BTAtom <$> atomOf env c
  RTStr s    -> BTAtom <$> stringAtom env cctx.ccFn s
  RTBool _   ->
    Left [ blawxErr cctx.ccFn Nothing
             (LEUnsupported "boolean in term position (Blawx)")
             "a boolean value has no Blawx term image; only unary attributes carry truth" ]
  RTNil      -> Right BTNil
  RTCons h t -> BTCons <$> convertTerm env cctx h <*> convertTerm env cctx t

-- | A string literal becomes an atom in the one global namespace; a mangled
-- string that lands on a /declared/ atom would silently conflate two
-- identities, so it is rejected rather than renamed (a string is quoted
-- verbatim in the source — renaming it would change which facts it matches).
stringAtom :: Env -> Text -> Text -> Either [LowerError] BName
stringAtom env fn s =
  let atomT = blawxAtom s
  in case mkBName Nothing atomT of
       Just bn | not (atomT `Set.member` env.envAtomTexts) -> Right bn
       _ ->
         Left [ blawxErr fn Nothing
                  (LEUnsupported "string literal (Blawx)")
                  ( "the string literal \"" <> s
                      <> "\" cannot become a fresh Blawx atom (invalid or collides \
                         \with a declared name)" ) ]

-- ---------------------------------------------------------------------------
-- Variables: naming and sorts
-- ---------------------------------------------------------------------------

bvar :: CCtx -> RVar -> BVar
bvar cctx v =
  MkBVar (Map.findWithDefault ("V" <> Text.textShow v.rvId) v.rvId cctx.ccNames)

bvarText :: BVar -> Text
bvarText (MkBVar t) = t

-- | First-appearance naming from the middle-end's rendering hints, uniquified
-- within the clause by a numeric suffix (@Years@, @Years2@, …). A trailing
-- digit is safe on a /variable/ — the @_\d+@ trap is the atom validator's.
nameVars :: [RVar] -> Map Int Text
nameVars = go Map.empty Set.empty
 where
  go named _ [] = named
  go named used (v : vs)
    | Map.member v.rvId named = go named used vs
    | otherwise =
        let base = varBase v.rvHint
            nm | base `Set.member` used = bump (2 :: Int) base
               | otherwise              = base
        in  go (Map.insert v.rvId nm named) (Set.insert nm used) vs
    where
      bump i base
        | cand `Set.member` used = bump (i + 1) base
        | otherwise              = cand
        where cand = base <> Text.textShow i

varBase :: Text -> Text
varBase h =
  let cleaned = Text.filter (\c -> isAsciiLower c || isAsciiUpper c || isDigit c || c == '_') h
      alpha   = Text.dropWhile (\c -> not (isAsciiLower c || isAsciiUpper c)) cleaned
  in  case Text.uncons alpha of
        Just (c, rest) -> Text.cons (toUpper c) rest
        Nothing        -> "V"

termVars :: RTerm -> [RVar]
termVars = \case
  RTVar v    -> [v]
  RTCons h t -> termVars h <> termVars t
  _          -> []

goalVars :: RGoal -> [RVar]
goalVars = \case
  RCall _ ts          -> concatMap termVars ts
  RNotCall _ ts       -> concatMap termVars ts
  RProj s _ v         -> termVars s <> [v]
  RUnify v t          -> v : termVars t
  RMatch v _          -> [v]
  RCmp _ x y          -> termVars x <> termVars y
  REval v e           -> v : arithVars e
  RFindAll t body out -> t : concatMap goalVars body <> [out]
  RAggregate _ l out  -> [l, out]
 where
  arithVars = \case
    RANum _     -> []
    RAVar v     -> [v]
    RANeg e     -> arithVars e
    RABin _ l r -> arithVars l <> arithVars r

-- | The one linear sort-recovery pass the shared IR's haddock prescribes.
-- Only completeness enough for the @REq@ dispatch and guards is needed; an
-- unknown sort simply reads as non-numeric.
varSorts :: Env -> RPred -> RClause -> Map Int RSort
varSorts env p cl = foldl' goalSort headSorts cl.rcBody
 where
  headSorts = foldl' headTerm Map.empty
    (zip cl.rcHead (p.rpParams <> maybeToList p.rpResult))
  headTerm m (t, s) = case (t, s) of
    (RTVar v, _)               -> Map.insert v.rvId s m
    (RTCons h rest, RSList el) -> headTerm (headTerm m (h, el)) (rest, RSList el)
    _                          -> m
  goalSort m = \case
    RProj _ f v ->
      maybe m (\s -> Map.insert v.rvId s m) (Map.lookup f.rnUnique env.envFieldSort)
    RCall n args
      | Just (Just res) <- Map.lookup n.rnUnique env.envPredResult
      , (RTVar v : _) <- reverse args
        -> Map.insert v.rvId res m
      | otherwise -> m
    RNotCall {} -> m
    RUnify v t -> case t of
      RTNum _ -> Map.insert v.rvId RSNum m
      _       -> m
    RMatch {} -> m
    RCmp {} -> m
    REval v _ -> Map.insert v.rvId RSNum m
    RFindAll tmpl body out ->
      let m' = foldl' goalSort m body
      in  Map.insert out.rvId
            (RSList (Map.findWithDefault (RSOpaque "findall template") tmpl.rvId m')) m'
    RAggregate _ _ out -> Map.insert out.rvId RSNum m

isNumeric :: CCtx -> RTerm -> Bool
isNumeric cctx = \case
  RTNum _ -> True
  RTVar v -> Map.lookup v.rvId cctx.ccSorts == Just RSNum
  _       -> False

-- | The declared record a term's recovered sort __contains__, paired with that
-- sort, if it contains one. Everything record-shaped is a variable by the time
-- it reaches here (the middle-end is in ANF: a record-typed @GIVEN@ parameter,
-- the target of an 'RProj' over an object-valued field, and the result of a
-- record-returning 'RCall' are all variables carrying their sort out of
-- 'varSorts').
--
-- __The search descends 'RSList' and 'RSMaybe'__, because a container of
-- records diverges exactly as a bare record does: L4 compares the container
-- element-wise by value, Blawx unifies it element-wise by atom, and the
-- occurrence-keyed flattening gives the elements different atoms. Measured
-- 2026-09-02: before the descent, a @LIST OF Player@ field compared with
-- @EQUALS@ lowered clean and emitted @Members = Members2@ (§11 W1). @RSList@ of
-- @RSMaybe@ of a record is reachable — 'blawxValueType' types any @RSList@ as
-- @BVList@ without looking inside — which is what
-- @jl4\/examples\/blawx\/not-ok\/record-identity-list.l4@ exercises; a bare
-- @MAYBE@ record is refused earlier, by that same ontology check.
--
-- __An @ASSUME T IS A TYPE@ is deliberately not a record here.__ 'RSRecord'
-- carries both a @DECLARE … HAS@ record and an abstract category, and
-- "L4.Relational.IR" says a consumer that needs to tell them apart looks the
-- name up among the declared records — which is what 'envDeclRecords' is. The
-- distinction matters because an abstract category has no fields for L4 to
-- compare structurally: its values are atoms on both sides, @=@ on atoms is the
-- faithful image, and refusing it would delete an emission that works and
-- recommend an edit (compare a FIELD) that has nothing to name.
recordInSort :: Env -> CCtx -> RTerm -> Maybe (RName, RSort)
recordInSort env cctx = \case
  RTVar v -> do
    s <- Map.lookup v.rvId cctx.ccSorts
    fmap (\r -> (r, s)) (peel s)
  _ -> Nothing
 where
  peel = \case
    RSRecord r | Set.member r.rnUnique env.envDeclRecords -> Just r
    RSList s  -> peel s
    RSMaybe s -> peel s
    _         -> Nothing

-- | The printed name of an 'RSOpaque' inside an operand's recovered sort, at any
-- nesting of @LIST OF@ and @MAYBE@ — the sibling of 'recordInSort' for the case
-- where the sort kept a name and lost the identity. See 'recordIdentity'.
opaqueInSort :: CCtx -> RTerm -> Maybe Text
opaqueInSort cctx = \case
  RTVar v -> Map.lookup v.rvId cctx.ccSorts >>= peel
  _ -> Nothing
 where
  peel = \case
    RSOpaque t -> Just t
    RSList s   -> peel s
    RSMaybe s  -> peel s
    _          -> Nothing

-- | An 'RSort' in the surface language's spelling, for a diagnostic. Names are
-- 'rnBase' — this is the message a reader of the @.l4@ sees, not the debug dump
-- ("L4.Relational.Debug".@renderSort@ renders the same shapes against a
-- 'DisplayNames' map instead).
sortText :: RSort -> Text
sortText = \case
  RSBool     -> "BOOLEAN"
  RSNum      -> "NUMBER"
  RSString   -> "STRING"
  RSEnum n   -> n.rnBase
  RSRecord n -> n.rnBase
  RSList s   -> "LIST OF " <> sortText s
  RSMaybe s  -> "MAYBE " <> sortText s
  RSOpaque t -> t

-- | __Record identity does not survive the flattening__ (BLAWX-EXPORT-SPEC
-- §11 W1, measured 2026-09-02). L4 compares records __by value__; Blawx
-- compares objects __by atom__; and R11's query flattening emits one object per
-- /occurrence/ of a record value, so two structurally equal records reach
-- s(CASP) as two distinct atoms and the comparison answers differently — the
-- §3.2.1 failure class, source that parses, type-checks and means something
-- else. It was silent until this refusal: the first Rock Paper Scissors
-- encoding lowered clean, L4 said @TRUE@ and the tier-1 harness said no model
-- (@jl4\/examples\/blawx\/not-ok\/record-identity.l4@ is that encoding, kept).
--
-- __What is refused is exactly this__: an 'REq' or 'RNeq' either of whose
-- operands is a variable whose recovered sort /contains/ a declared record sort
-- — directly, or under any nesting of @LIST OF@ and @MAYBE@ ('recordInSort').
-- Nothing else. An @ASSUME@d abstract category is not refused (see
-- 'recordInSort').
--
-- __The 'RSOpaque' escape is reachable, and is refused too__ (found in review,
-- measured 2026-09-02). A record @DECLARE@d in an IMPORTed module reaches the
-- emitter as @RSOpaque \"\<Section\>.Player\"@: the sort carries a printed name
-- and no 'RName', so 'recordInSort' has nothing to look up in 'envDeclRecords'
-- and the comparison lowered with @EXIT=0@, emitting exactly the @A = B@
-- identity the refusal exists to stop. An earlier draft of this note said no
-- such case was known to be reachable; it was wrong. An opaque sort is not
-- /known/ to be a record either — that is what opaque means — so the honest
-- answer is a refusal of its own, with its own wording, rather than a silent
-- pass.
--
-- Refusing is a v1 measure, not the fix. The fix is to hash-cons
-- structurally-equal record arguments in 'skolemise' so one distinct value
-- becomes one object, after which this check lifts; §11 W1 records it as the
-- next step. Until then the diagnostic must name a reachable edit, so it names
-- both: state the rule once per slot (which needs no identity — that is what
-- the shipped @rps.l4@ does), or compare a field whose sort /is/ an atom.
recordIdentity :: Env -> CCtx -> Text -> RTerm -> RTerm -> Either [LowerError] ()
recordIdentity _env cctx opName x y
  | Just t <- opaqueInSort cctx x <|> opaqueInSort cctx y =
      Left [ blawxErr cctx.ccFn Nothing
               (LEUnsupported "record identity (Blawx)")
               ( opName <> " on operands of opaque type `" <> t
                   <> "` has no faithful Blawx image: the sort reaches this leg with \
                      \no name to look up, so the emitter cannot tell whether it is a \
                      \record — and if it is, L4 compares records by value while Blawx \
                      \compares objects by atom, which answers differently under R11's \
                      \query flattening. An imported `DECLARE` is the reachable case. \
                      \State the rule once per slot so no identity is needed, or compare \
                      \an enum- or number-valued FIELD of the two values instead" ) ]
recordIdentity env cctx opName x y =
  case recordInSort env cctx x <|> recordInSort env cctx y of
    Nothing         -> Right ()
    Just (cat, srt) ->
      Left [ blawxErr cctx.ccFn Nothing
               (LEUnsupported "record identity (Blawx)")
               ( opName <> " on operands of " <> operand cat srt
                   <> " has no faithful Blawx image: L4 compares records by \
                      \value, Blawx compares objects by atom, and the query \
                      \flattening (R11) emits one object per occurrence of a \
                      \record value — so two structurally equal `" <> cat.rnBase
                   <> "` records arrive as two distinct atoms and the comparison \
                      \silently answers differently. State the rule once per slot \
                      \so no identity is needed (see jl4/examples/blawx/rps.l4), \
                      \or compare an enum- or number-valued FIELD of the two \
                      \records instead of the records themselves" ) ]
 where
  -- The bare case keeps its original wording; a container says what it is and
  -- then names the record inside it, because "of record type `Player`" would be
  -- a false description of a `LIST OF Player` operand.
  operand cat = \case
    RSRecord _ -> "record type `" <> cat.rnBase <> "`"
    s -> "type `" <> sortText s <> "`, which contains the record type `"
           <> cat.rnBase <> "`,"

-- ---------------------------------------------------------------------------
-- Queries → tests (R11)
-- ---------------------------------------------------------------------------

-- | One 'BTest' per @#EVAL@\/@#ASSERT@: category facts, the flattened input
-- facts (booleans as signed unary facts, never @fact_scenario@), the
-- @#ASSERT@ constraint, then the query as the last block of its own stack.
convertQuery :: Env -> RQuery -> Either [LowerError] BTest
convertQuery env q = do
  goalAtom <- atomOf env q.rqGoal
  skolems  <- skolemise env q
  let fctx = MkFCtx { fcFn = "#" <> q.rqId, fcSkolems = skolems }
  catFacts <- collectE
    [ (\cat -> BFact True cat [BTAtom sk]) <$> atomOf env catName
    | (_, (sk, catName)) <- skolems
    ]
  facts    <- collectE (map (convertFact env fctx) q.rqFacts)
  args     <- collectE (map (convertFactTerm env fctx) q.rqArgs)
  let outVar = [ MkBVar (varBase v.rvHint) | v <- maybeToList q.rqOut ]
      queryArgs = args <> map BTVar outVar
  constraint <- case (q.rqKind, q.rqExpected) of
    (RQAssert, Just expected) -> do
      -- runtime-checked on the Blawx side too: the constraint forbids models
      -- where the asserted goal fails (NAF is right regardless of kind here —
      -- the goal is a computed decision, never an input)
      expectedTs <- case (q.rqOut, expected) of
        (Just _, t)            -> (: []) <$> convertFactTerm env fctx t
        (Nothing, RTBool True) -> pure []
        (Nothing, t)           ->
          Left [ blawxErr fctx.fcFn q.rqProv.rpvRange
                   (LEUnsupported "#ASSERT shape (Blawx)")
                   ( "a boolean #ASSERT can only expect TRUE; got "
                       <> Text.textShow t ) ]
      pure [BConstraint [BGNaf goalAtom (args <> expectedTs)]]
    _ -> pure []
  pure MkBTest
    { btName   = slugify q.rqId
    , btStacks = [ catFacts <> facts <> constraint
                 , [BQuery [BGCall True goalAtom queryArgs]]
                 ]
    , btComment = Nothing
    , btProv   = Just (q.rqProv.rpvUnique, q.rqProv.rpvRange)
    }

-- | R11 as ruled ("as proposed"): __one @#abducible@ interview test per
-- module__ — the module's input predicates (and their owning categories)
-- declared abducible, then the first exported decision queried over free
-- variables. This is what powers Blawx's hypothetical reasoning and
-- "Relevant Statements" (spec §4.10); the shipped witness for the byte shape
-- is @numerical_constraints.yaml@'s test (@#abducible person(Person).@ /
-- @#abducible age(Person,Age).@ / @?- is_sucker(Person).@ — one block per
-- stack). Decisions made here, so nobody re-derives them:
--
-- * emitted only when the module has at least one 'RInput' predicate: with
--   nothing to abduce the query would run the decision over wholly unbound
--   arguments, which for a recursive module (sumlist) is an unbounded
--   search, not an interview. __This is a ruling, not a deferral.__ P1 left
--   it open whether a module with no /record/ inputs could get an interview;
--   the @ASSUME@ widening answers half of it — an @ASSUME@-style module has
--   no @DECLARE@ at all and still gets one, because 'RInput' no longer
--   implies \"stored field\" — and closes the other half: @sumlist@ has
--   neither kind of input (its parameters are @LIST OF NUMBER@), so it gets
--   no interview permanently. The gate is \"has an abducible input\", and a
--   list-recursive module has none in either source;
-- * variable naming follows the declaration blocks' convention (@X@ /
--   @X,Y@; @A@… above arity 2) — each directive's variables scope to
--   itself, so sharing letters is cosmetic and matches the shipped example;
-- * the query subject is the FIRST exported decision (document order): the
--   spec says one test per module and does not rank decisions, and first-in-
--   file is the module's headline decision by the R4 section convention;
-- * the test is named @interview@ and rides last, after the per-directive
--   tests; the tier-1 harness skips it when pairing tests with oracles (it
--   has no L4 oracle — abduction is not evaluation).
--
-- * a boolean input is declared abducible in both signs (@#abducible p(X).@ and
--   @#abducible -p(X).@). With only the positive one, a decision reached
--   through a classical negation (@-p@, of an input or, since #1177, of a
--   decision) had no answer in this test: run under s(CASP) 1.1.4, the
--   interview of rodents.l4 had one before #1177 and none after it, and
--   alcohol.l4's never had one; with both, each has one (measured). The
--   negative abducible is an @assume@ block holding a @logical_negation@, and
--   the headless fixpoint harness regenerates it byte for byte. A value-typed
--   input is never negated, so it keeps its one declaration. Decided by Claude
--   2026-12-25, accepted by Meng 2026-12-26.
interviewTest :: Env -> RelProgram -> [RPred] -> Either [LowerError] (Maybe BTest)
interviewTest env prog exported = case (inputs, exported) of
  ([], _)         -> Right Nothing
  (_, [])         -> Right Nothing  -- unreachable: lowerBlawx rejects no-export
  (_, first0 : _) -> do
    catAbds <- collectE
      [ (\a -> BAbducible True a [BTVar (MkBVar "X")]) <$> atomOf env cat
      | cat <- cats
      ]
    -- A boolean input is declared abducible in both signs, the positive one
    -- first: a rule that negates it (@-p@, which is what @NOT@ over an input or
    -- a decision becomes) can only be satisfied in the interview by assuming
    -- the negative.
    inpAbds <- collectE $ concat
      [ [ (\a -> BAbducible sgn a (map (BTVar . MkBVar) (declVars (inputArity p))))
            <$> atomOf env p.rpName
        | sgn <- True : [ False | isBooleanInput p ]
        ]
      | p <- inputs
      ]
    qAtom <- atomOf env first0.rpName
    let qArity = length first0.rpParams + maybe 0 (const 1) first0.rpResult
        query  = BQuery [BGCall True qAtom (map (BTVar . MkBVar) (declVars qArity))]
    pure $ Just MkBTest
      { btName   = "interview"
      , btStacks = [ [b] | b <- catAbds <> inpAbds ] <> [[query]]
      , btComment = Nothing
      , btProv   = Nothing
      }
 where
  inputs = [ p | p <- prog.rpgPreds, p.rpKind == RInput ]
  -- The subject's category, read off the predicate's OWN signature rather than
  -- from the field table, because an ASSUME-derived input has no field to look
  -- up. Byte-identical on a field-derived input: 'inputPreds' builds its
  -- rpParams as @[RSRecord \<owning record\>]@, from the same walk that fills
  -- @envFieldCat@.
  cats = nubOrdOn (.rnUnique)
    [ cat
    | p <- inputs
    , (s : _) <- [p.rpParams]
    , Just cat <- [categoryOf s]
    ]
  -- Its arity, likewise from the signature — and equal to the arity of the
  -- declaration block, which is the shape the abducible has to match. A boolean
  -- attribute is unary (truth rides the sign): a stored BOOLEAN field spells
  -- that as @rpResult = Just RSBool@ and an ASSUMEd boolean as
  -- @rpResult = Nothing@ (the output argument is dropped), and both land on 1.
  inputArity p =
    length p.rpParams + case p.rpResult of
      Just RSBool -> 0
      Just _      -> 1
      Nothing     -> 0
  -- Truth rides the sign of a boolean input, so only it has a negative.
  isBooleanInput p = case p.rpResult of
    Nothing       -> True
    Just RSBool   -> True
    Just _        -> False
  declVars n
    | n <= 2    = take n ["X", "Y"]
    | otherwise = take n ["A","B","C","D","E","F","G","H","I","J"]

-- | Test names are Django's @(ruledoc, slug)@ URL identity: a duplicate is
-- unreachable or ambiguous after import, so — mirroring the atom-collision
-- discipline — duplicates are rejected by name rather than uniquified
-- silently.
checkTestNames :: [BTest] -> Either [LowerError] ()
checkTestNames tests =
  case [ n | (n : _ : _) <- group (sort [ t.btName | t <- tests ]) ] of
    [] -> Right ()
    dups ->
      Left
        [ blawxErr "" Nothing
            (LEUnsupported "test name collision (Blawx)")
            ( "distinct test directives slugify to the same Blawx test name(s) "
                <> Text.intercalate ", " [ "`" <> d <> "`" | d <- dups ]
                <> " — Django resolves tests by (ruledoc, slug), so a duplicate \
                  \is unreachable after import; rename the directive(s)" )
        ]

data FCtx = MkFCtx
  { fcFn      :: !Text
  , fcSkolems :: ![(Int, (BName, RName))]   -- ^ rvId → (constant, category)
  }

-- | Ground every subject variable: first letter of the category atom plus a
-- per-letter, per-query ordinal, bumped past any declared atom.
skolemise :: Env -> RQuery -> Either [LowerError] [(Int, (BName, RName))]
skolemise env q = go [] Map.empty subjects
 where
  -- every variable anywhere in the query, in first-appearance order
  vars = nubOrdOn (.rvId)
    (concatMap termVars q.rqArgs <> concatMap (concatMap termVars . (.rfaArgs)) q.rqFacts)
  subjects = vars
  categoryFor v =
    listToMaybe
      [ catName
      | f <- q.rqFacts
      , (RTVar v' : _) <- [f.rfaArgs]
      , v'.rvId == v.rvId
      , Just catName <- [Map.lookup f.rfaPred.rnUnique env.envFieldCat]
      ]
  go acc _ [] = Right (reverse acc)
  go acc counters (v : vs) = case categoryFor v of
    Nothing ->
      Left [ blawxErr ("#" <> q.rqId) q.rqProv.rpvRange
               (LEUnsupported "query subject of unknown category (Blawx)")
               ( "the query variable `" <> v.rvHint
                   <> "` has no input facts naming a declared record field, so its \
                     \category (and skolem constant) cannot be recovered" ) ]
    Just catName -> do
      catAtom <- atomOf env catName
      let initial = Text.take 1 (bNameText catAtom)
          taken t = t `Set.member` env.envAtomTexts
                      || t `Map.member` env.envStringAtoms
                      || t `elem` [ bNameText sk | (_, (sk, _)) <- acc ]
          next :: Int -> (Int, Text)
          next i =
            let cand = initial <> Text.textShow i
            in  if taken cand then next (i + 1) else (i, cand)
          (used, skText) = next (1 + Map.findWithDefault 0 initial counters)
      case mkBName Nothing skText of
        Nothing ->
          Left [ blawxErr ("#" <> q.rqId) q.rqProv.rpvRange
                   (LEUnsupported "skolem naming (Blawx)")
                   ("could not mint a skolem constant `" <> skText <> "`") ]
        Just sk ->
          go ((v.rvId, (sk, catName)) : acc) (Map.insert initial used counters) vs

convertFact :: Env -> FCtx -> RFact -> Either [LowerError] BBlock
convertFact env fctx f = do
  a <- atomOf env f.rfaPred
  case (Map.lookup f.rfaPred.rnUnique env.envFieldSort, f.rfaArgs) of
    -- a boolean field's fact is the signed unary assertion (R5's loud-absence
    -- side: FALSE is stated classically, not left to fail)
    (Just RSBool, [subj, RTBool b]) -> do
      s <- convertFactTerm env fctx subj
      pure (BFact b a [s])
    _ -> do
      ts <- collectE (map (convertFactTerm env fctx) f.rfaArgs)
      pure (BFact True a ts)

convertFactTerm :: Env -> FCtx -> RTerm -> Either [LowerError] BTerm
convertFactTerm env fctx = \case
  RTVar v -> case lookup v.rvId fctx.fcSkolems of
    Just (sk, _) -> Right (BTAtom sk)
    Nothing ->
      Left [ blawxErr fctx.fcFn Nothing
               (LEUnsupported "unskolemised query variable (Blawx)")
               ("variable `" <> v.rvHint <> "` reached fact emission unskolemised") ]
  RTNum q    -> BTNum <$> integral fctx.fcFn q
  RTAtom c   -> BTAtom <$> atomOf env c
  RTStr s    -> BTAtom <$> stringAtom env fctx.fcFn s
  RTBool _   ->
    Left [ blawxErr fctx.fcFn Nothing
             (LEUnsupported "boolean in term position (Blawx)")
             "a boolean fact value must ride its field's sign, not a term" ]
  RTNil      -> Right BTNil
  RTCons h t -> BTCons <$> convertFactTerm env fctx h <*> convertFactTerm env fctx t

-- | Django test-name slug: @[-a-zA-Z0-9_]+@.
slugify :: Text -> Text
slugify t =
  let kept = Text.filter (\c -> isAsciiLower c || isAsciiUpper c || isDigit c || c == '_' || c == '-') t
  in  if Text.null kept then "test" else kept

-- ---------------------------------------------------------------------------
-- Shared helpers
-- ---------------------------------------------------------------------------

blawxErr :: Text -> Maybe SrcRange -> LowerErrorKind -> Text -> LowerError
blawxErr fn rng kind msg =
  MkLowerError { errFn = fn, errRange = rng, errKind = kind, errMsg = msg }

-- | Validation-style accumulation: every 'Left' contributes its errors.
collectE :: [Either [LowerError] a] -> Either [LowerError] [a]
collectE es = case concat [ e | Left e <- es ] of
  []   -> Right [ a | Right a <- es ]
  errs -> Left errs
