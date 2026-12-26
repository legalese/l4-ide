-- | Render a 'BlawxDoc' to the s(CASP) text Blawx itself would generate.
--
-- __Byte-exactness is the contract__ (BLAWX-EXPORT-SPEC R10\/R12): the Blawx
-- editor regenerates every workspace's @scasp_encoding@ from its blocks on
-- save, so our emitted text must be the fixpoint of that regeneration —
-- including @scasp_generator.js@'s quirks, which are reproduced and never
-- repaired. Reference: generator at Blawx commit @02eded1@, cross-checked
-- byte-for-byte against @life_act.yaml@'s @sec_1_section@ (the one shipped
-- example that matches the current generator; the templates below cite
-- generator line numbers). See @p1-design\/emit-plan.md@ for the derivation.
--
-- Output is built as plain 'Text' (not a @Doc@) so spacing is exact and
-- golden-stable — the same rationale as "L4.OpenFisca.Emit".
--
-- The quirks, so nobody "fixes" them:
--
-- 1. The negative @blawx_defeated@ @#pred@ of the /attribute/ and
--    /relationship/ variants omits "it is not the case that" (generator
--    949\/1020\/1388); the /category/ variant includes it (1099).
-- 2. The "During Positive Neither" frame axiom carries a spurious,
--    self-contradictory @blawx_becomes(-p,datetime(Start))@ goal (generator
--    997, parallels 1068\/1147\/1436) — the axiom can never fire.
-- 3. The "During Negative Neither" frame axiom fails to sign-flip that same
--    goal (generator 1006, parallels 1077\/1156\/1445): it reads
--    @blawx_becomes(-p,…)@ where the sign mirror requires @blawx_becomes(p,…)@.
-- 4. The relationship variant's @#pred@ NLG does not escape @'@ in the
--    /postfix/ slot (generator 1378 escapes only the prefixes); the category
--    and attribute variants escape all slots.
--
-- __Arithmetic is the generator's image__ (adopted 2026-08-19, R12-delegated
-- sub-decision; spec §8.12): @math_operation@ emits @( left op right )@ with
-- one space immediately inside each paren (generator 557-563), and Blockly's
-- @valueToCode@ adds no wrapper (both operand sites pass @ORDER_ATOMIC@, the
-- block returns @ORDER_ATOMIC@, @ORDER_OVERRIDES@ is empty — the
-- ATOMIC-ATOMIC carve-out fires), so every binary node carries exactly one
-- paren layer. 'BANeg' has no block of its own: a negated literal folds into
-- @number_value@'s signed field, and any other negation becomes @( 0 - e )@.
-- P1's minimal-paren deviation is retired — it was not reachable from any
-- workspace, so an arithmetic-bearing rule could never have satisfied the
-- re-save fixpoint. The image is read from the generator source, not
-- witnessed by a shipped example (@life_act.yaml@ has no arithmetic and every
-- other shipped example is stale-generator); it is /executed/ by the headless
-- fixpoint harness. See @p3-design\/arith-plan.md@.
--
-- The paired Blockly XML is "L4.Blawx.EmitXml"'s job (P3);
-- 'renderBlawxYaml' stores both, and the two must agree — the XML is what
-- makes the editor regenerate /this/ text on save.
module L4.Blawx.Emit
  ( renderScasp
  , renderBlawxYaml
  , renderPlDump
  , renderPlDumpWith
  , renderRuleText
  , renderWorkspaceScasp
  , renderTestScasp
  , renderBlock
  , renderGoal
  , renderTerm
  , blawxXmlGaps
  ) where

import Base
import qualified Base.Text as Text
import Data.Char (isAlphaNum, isDigit)
import Data.Ratio (denominator, numerator)

import L4.Blawx.EmitXml (BlawxXml (..), renderDocXml, renderXmlGap)
import L4.Blawx.IR
import L4.Interchange.Fidelity (FidelityNote (..), FidelitySeverity (..))

-- ---------------------------------------------------------------------------
-- Document and workspace assembly
-- ---------------------------------------------------------------------------

-- | The concatenated s(CASP) of every workspace, in document order, separated
-- by one blank line — the ruledoc-level load image. The @.pl@ sibling dump
-- prepends a provenance header and a trailing newline at the CLI; the
-- per-workspace @scasp_encoding@ stored in the @.blawx@ YAML is
-- 'renderWorkspaceScasp', never this.
renderScasp :: BlawxDoc -> Text
renderScasp doc =
  Text.intercalate "\n\n" (map renderWorkspaceScasp doc.bdWorkspaces)

-- | One workspace's @scasp_encoding@, __without__ a trailing newline (stored
-- values end at the final @.@ — emit-plan §1). Blocks chained in one stack
-- are joined with no blank line; separate stacks are separated by one blank
-- line (byte-load-bearing; evidence: @life_act.yaml@'s three declaration
-- blocks run L0–L131 with no internal blank, the rule stack begins after a
-- single blank at L132).
renderWorkspaceScasp :: BWorkspace -> Text
renderWorkspaceScasp ws = renderStacks ws.bwStacks

-- | One test's @scasp_encoding@: same stack layout as a workspace (facts and
-- constraints in their stacks, the @?- …@ query the last line of the last
-- stack — the reasoner scans for it there and chops the final @.@ blindly).
renderTestScasp :: BTest -> Text
renderTestScasp t = renderStacks t.btStacks

-- | Empty stacks contribute no bytes and are filtered rather than rendered as
-- stray blank lines (a test with no scenario facts still carries the empty
-- facts stack structurally — see 'L4.Blawx.IR.BTest').
--
-- The blank line goes between 'blockRuns', not between 'bwStacks' entries:
-- only the declaration and fact blocks chain, so a stack that mixes them with
-- a constraint, an abducible, a rule or a query draws as several canvas
-- roots, and @Generator.workspaceToCode@ puts a blank line between roots.
-- Reading the boundary from 'L4.Blawx.IR.blockRuns' is what keeps this
-- renderer and "L4.Blawx.EmitXml" from disagreeing about it.
renderStacks :: [[BBlock]] -> Text
renderStacks stacks =
  scrubTrailingBlanks $
    Text.intercalate "\n\n"
      [ Text.intercalate "\n" (map renderBlock (runBlocks run))
      | stack <- filter (not . null) stacks
      , run <- blockRuns stack
      ]

-- | Blockly's own last act before handing back a workspace's code. The tail of
-- @Generator.workspaceToCode@ (Blockly 10.1.3, @blockly_compressed.js@) is
--
-- > b = b.join("\n"); b = this.finish(b);
-- > b = b.replace(/^\s+\n/, ""); b = b.replace(/\n\s+$/, "\n");
-- > return b = b.replace(/[ \t]+\n/g, "\n");
--
-- so __every trailing space or tab before a newline is stripped from the whole
-- workspace__, not by any generator arm. The stored @scasp_encoding@ is that
-- scrubbed text (@buttons.js:24@, @:487@), so it is the fixpoint target and
-- this belongs here rather than in a block renderer.
--
-- It matters for exactly one arm today: @sCASP['unattributed_rule']@ emits
-- @\" :- \\n\"@ with a trailing space (@scasp_generator.js:228@, unchanged
-- since the generator was written), yet bird's stored @sec_5_section@ reads
-- @blawx_applies(sec_5_section,A) :-\\nnot -blawx_applies(…)@ with no space.
-- The scrub is why. 'renderBlock' keeps the generator's literal bytes so the
-- two facts stay separately documented and separately testable.
--
-- The last line is scrubbed too: the real output ends @\".\\n\"@ where ours
-- stops at the @.@, so a trailing space at our end of text sits before a
-- newline in Blockly's.
--
-- __Byte-inert on every P1\/P3 golden__ — measured: no line of any committed
-- @.blawx@ or @.pl@ golden ends in a space or a tab. The two sibling scrubs
-- (@^\\s+\\n@, @\\n\\s+$@) cannot fire on our shapes: a workspace's first block
-- never begins with whitespace, and its text always ends at a @.@.
scrubTrailingBlanks :: Text -> Text
scrubTrailingBlanks =
  Text.intercalate "\n"
    . map (Text.dropWhileEnd (\c -> c == ' ' || c == '\t'))
    . Text.splitOn "\n"

-- ---------------------------------------------------------------------------
-- The .blawx YAML stream (R1) and the sibling .pl dump
-- ---------------------------------------------------------------------------

-- | The import-shaped @.blawx@ fixture stream: one flat Django-dumpdata-style
-- YAML list — exactly one @blawx.ruledoc@ FIRST (placeholder pk and owner;
-- @\/import\/@ remaps pk, owner and each ruledoc FK), then the
-- @blawx.workspace@ rows in document order, then the @blawx.blawxtest@ rows.
-- @akoma_ntoso@\/@navtree@\/@rule_slug@ are omitted (recomputed by
-- @pre_save@). Field order per model mirrors the ACCEPTED exemplar
-- (@p1-design\/emit-plan.md@ §6).
--
-- Each row stores TWO texts, and they are two views of one block structure:
-- @scasp_encoding@ from 'renderWorkspaceScasp' \/ 'renderTestScasp', and
-- @xml_content@ from "L4.Blawx.EmitXml"'s 'renderDocXml' — the blocks that
-- make the editor regenerate that same encoding on save (R12). A row whose
-- blocks have no XML image keeps an empty @xml_content@; that row is a
-- __data-loss trap__ (opening it shows a blank canvas whose Save writes an
-- empty @scasp_encoding@ back over the rule), so the reason is carried out
-- through 'blawxXmlGaps' and the CLI prints it. No corpus golden may contain
-- such a row — @jl4\/tests-cli@ asserts it.
--
-- Hand-rolled and line-oriented — no YAML library — for golden stability:
-- both stored texts are @|-@ block scalars (strip chomping realises \"no
-- trailing newline inside the value\") indented six spaces, @rule_text@ is
-- one double-quoted @\\n@-escaped line, and placeholder pks number 1..n per
-- model.
renderBlawxYaml :: BlawxDoc -> Text
renderBlawxYaml doc =
  Text.unlines (ruledocRow <> concat wsRows <> concat testRows)
 where
  xml = renderDocXml doc
  ruledocRow =
    [ "- model: blawx.ruledoc"
    , "  pk: 1"
    , "  fields:"
    , "    ruledoc_name: " <> yamlScalar doc.bdName
    , "    rule_text: " <> yamlDoubleQuoted (renderRuleText doc.bdRuleText)
    , "    scasp_encoding: ''"
    , "    tutorial: ''"
    , "    owner: 1"
    , "    published: true"
    ]
  wsRows =
    [ [ "- model: blawx.workspace"
      , "  pk: " <> Text.textShow (k :: Int)
      , "  fields:"
      , "    ruledoc: 1"
      , "    workspace_name: " <> renderSectionRef ws.bwName
      ]
        <> yamlBlockScalar "xml_content" x
        <> yamlBlockScalar "scasp_encoding" (renderWorkspaceScasp ws)
    | (k, ws, x) <- zip3 [1 ..] doc.bdWorkspaces xml.bxWorkspaces
    ]
  testRows =
    [ [ "- model: blawx.blawxtest"
      , "  pk: " <> Text.textShow (k :: Int)
      , "  fields:"
      , "    ruledoc: 1"
      , "    test_name: " <> yamlScalar t.btName
      ]
        <> yamlBlockScalar "xml_content" x
        <> yamlBlockScalar "scasp_encoding" (renderTestScasp t)
        <> [ "    tutorial: ''"
           , "    view: ''"
           , "    fact_scenario: ''"
           ]
    | (k, t, x) <- zip3 [1 ..] doc.bdTests xml.bxTests
    ]

-- | Why a @.blawx@ row came out with an empty @xml_content@, one line per
-- gap, for the CLI to print. Empty is the normal case and the only one the
-- corpus is allowed to be in; a non-empty result means the emitted project
-- contains a workspace or test the Blawx editor cannot draw, and therefore
-- would blank on its first save.
blawxXmlGaps :: BlawxDoc -> [Text]
blawxXmlGaps doc = map renderXmlGap (renderDocXml doc).bxGaps

-- | A stored-text field — @xml_content@ or @scasp_encoding@ — as a @|-@ block
-- scalar with every line indented six spaces (blank lines stay empty — YAML
-- forbids nothing, but trailing whitespace would be noise), or @''@ when the
-- text is empty. Strip chomping is what realises \"no trailing newline inside
-- the value\", which is also the form the server stores: DRF's @CharField@
-- has @trim_whitespace=True@, so a saved value comes back stripped either
-- way.
yamlBlockScalar :: Text -> Text -> [Text]
yamlBlockScalar field val
  | Text.null val = ["    " <> field <> ": ''"]
  | otherwise =
      "    " <> field <> ": |-"
        : [ if Text.null ln then "" else "      " <> ln
          | ln <- Text.splitOn "\n" val
          ]

-- | A plain scalar where safe, a double-quoted one otherwise. Names here are
-- module titles and test slugs; the plain set is deliberately conservative —
-- and excludes everything a YAML 1.1 loader would type as non-string: the
-- boolean\/null lexemes (@true@\/@no@\/@on@\/@null@\/…, case-insensitive)
-- and numeric-looking texts (@2020@, @1.5@, @-3@), which @yaml.safe_load@
-- would hand Django as a bool\/int\/float where a CharField expects a string.
yamlScalar :: Text -> Text
yamlScalar t
  | plainSafe = t
  | otherwise = yamlDoubleQuoted t
 where
  plainSafe = case Text.uncons t of
    Nothing -> False
    Just (c, _) ->
      (isAlphaNum c)
        && Text.all (\x -> isAlphaNum x || x `elem` (" _.()-" :: String)) t
        && not (" " `Text.isSuffixOf` t)
        && not yamlTyped
  yamlTyped = Text.toLower t `elem` yamlLexemes || numericLike
  yamlLexemes =
    [ "true", "false", "yes", "no", "on", "off", "null", "none", "~" ] :: [Text]
  numericLike =
    Text.all (\x -> isDigit x || x `elem` (".+-eE_" :: String)) t

yamlDoubleQuoted :: Text -> Text
yamlDoubleQuoted t = "\"" <> Text.concatMap esc t <> "\""
 where
  esc = \case
    '\\' -> "\\\\"
    '"'  -> "\\\""
    '\n' -> "\\n"
    c    -> Text.singleton c

-- | The CLEAN @rule_text@ (R4): title, blank line, flat numbered sections —
-- section /n/ yields AKN eId @sec_n@, hence workspace @sec_n_section@. The
-- eId prediction was verified two ways: against the container's regenerated
-- AKN in the tier-2 smoke (hand-capitalized exemplar), and by running
-- clean-law 0.0.4's @generate_akn@ over every golden's synthesized
-- @rule_text@ (each parses, and its eIds match the emitted workspace names
-- exactly — CLEAN requires the uppercase-initial title Lower now
-- guarantees). Newlines are @\\n@; no sub-provisions, no indentation.
--
-- The numbers come from 'BSection', which since spec §11 W3 the author may pin,
-- so this renders whatever ascending set 'brSections' carries rather than
-- @1..n@ — @rps.l4@ emits @3.@ and @4.@ and nothing else. That check is now a
-- script rather than an ad-hoc run: @etc\/blawx-eid-harness.py@ (2026-09-02,
-- 12 of 12 goldens agree). It is what caught the two seeds' own defect: while
-- the section number was written BOTH by this function and by the author's
-- prose, @\"1. 4. The winner …\"@ parsed as clean-law's insert index and yielded
-- eId @sec_1_ 4@, so every canvas in @rps.blawx@ and @beard.blawx@ was
-- orphaned.
--
-- __The @\". \"@ this writes is a @DOT@ in clean-law's index grammar__, so a
-- 'bsText' opening on a digit would be swallowed by the same insert index. That
-- invariant is enforced upstream, in @L4.Blawx.Lower.sectionTexts@, so that
-- @L4.Blawx.Parse.parseRuleText@ stays this function's exact byte-level inverse
-- and the @--roundtrip@ property is untouched.
renderRuleText :: BRuleText -> Text
renderRuleText rt =
  rt.brTitle
    <> Text.concat
         [ "\n\n" <> Text.intercalate "\n" numbered
         | let numbered =
                 [ Text.textShow s.bsNumber <> ". " <> s.bsText
                 | s <- rt.brSections
                 ]
         , not (null numbered)
         ]

-- | The sibling @.pl@ dump (R1 \"dump the pl also alongside\"): a provenance
-- header, then the ruledoc-level concatenation of every workspace's encoding
-- ('renderScasp'), with a trailing newline (it is a standalone file, not a
-- stored encoding). No test encodings and no dedup pass — it is the
-- reasoner's pre-test load image; the tier-1 harness supplies libraries,
-- dedup, test facts and the query.
-- The second header line is the R5 epistemics disclosure the ruled spec
-- (§8.5, "as proposed") requires in the emitted header. It says how @NOT@ is
-- written because the first half of it is only true if no rule negates a
-- decision by failure to prove it: #1177 was exactly that, and the line
-- promised the opposite. Decided by Claude 2026-12-25, accepted by Meng
-- 2026-12-26.
renderPlDump :: Text -> BlawxDoc -> Text
renderPlDump = renderPlDumpWith []

-- | 'renderPlDump' with the lowering's notes in the header, one @%@ line each.
--
-- __Why the header, and why only these.__ The notes a lowering owes are of two
-- kinds: those that describe the /artifact/ (a construct emitted as something
-- else) and those that describe what the artifact /lacks/. A @TYPICALLY@ the
-- lowering dropped is the second kind, and a reader who opens the dump, or runs
-- it, has nothing else to tell them the program is missing a default the
-- source stated. The same notes go to stderr from @l4 export blawx@; this puts
-- them where a saved file carries them (BLAWX-EXPORT-SPEC §5.1: "dropped with a
-- lowering note in the emitted header").
--
-- With no notes the output is byte-for-byte 'renderPlDump'\'s, so every dump of
-- a module that writes no @TYPICALLY@ is unchanged.
renderPlDumpWith :: [FidelityNote] -> Text -> BlawxDoc -> Text
renderPlDumpWith notes source doc =
  "% generated by l4 export blawx from " <> source
    <> " — raw concatenated s(CASP); tests live in the .blawx / tier-1 harness\n"
    <> "% epistemics (R5): an input that is neither asserted, denied, nor \
       \abducible yields NO MODEL (loud), never a silent false; NOT over an \
       \input is -p, and NOT over a decision is its classical complement, built \
       \from the decision's own rules, never negation as failure\n"
    <> Text.concat (map noteLine notes)
    <> "\n"
    <> renderScasp doc
    <> "\n"
 where
  noteLine n =
    "% " <> severityWord n.severity <> " " <> n.code <> " — " <> n.element <> ": "
      <> oneLine n.message <> "\n"
  severityWord = \case
    Blocking -> "blocking"
    Lossy    -> "lossy"
    Advisory -> "advisory"
  oneLine = Text.unwords . Text.words

-- ---------------------------------------------------------------------------
-- Blocks
-- ---------------------------------------------------------------------------

-- | One block's s(CASP) image, without a trailing newline. An
-- 'BAttributedRule' contains internal blank lines (the generator emits the
-- triple as three rules separated by blank lines inside one block).
renderBlock :: BBlock -> Text
renderBlock = \case
  BDeclareCategory d     -> declarationBlock (categoryVariant d)
  BDeclareAttribute d    -> declarationBlock (attributeVariant d)
  BDeclareRelationship d -> declarationBlock (relationshipVariant d)
  BAttributedRule r      -> ruleTriple r
  BFact sign p args      -> (if sign then "" else "-") <> atomApp p args <> "."
  BConstraint goals      ->
    -- multi-goal join is ",\n" per the generator's unattributed_constraint
    -- (scasp_generator.js:346-359, same join as attributed_rule); Lower
    -- currently emits single-goal constraints only, so the join is latent
    "false :- " <> Text.intercalate ",\n" (map renderGoal goals) <> "."
  BAbducible s p args    -> "#abducible " <> (if s then "" else "-") <> atomApp p args <> "."
  -- The query separator is ", " WITH a space (generator :200), unlike the
  -- ",\n" of attributed_rule / unattributed_rule / unattributed_constraint. A
  -- singleton reproduces the pre-P5 "?- p(…)." byte for byte.
  BQuery goals           -> "?- " <> Text.intercalate ", " (map renderGoal goals) <> "."
  -- The P5 import extension. The trailing "." on the three fact-position arms
  -- is sCASP['unattributed_fact']'s (generator :324-337): it appends ".\n"
  -- after each member whose own code does not already end in a newline — true
  -- of every one of these, false of the 44-line declaration blocks, which is
  -- exactly the split the arms above already encode.
  BDeclareObject d       -> objectDeclBlock d <> "."
  BOverrules o           -> overrulesBlock o <> "."
  BAssertGoal g          -> renderGoal g <> "."
  BUnattributedRule r    -> unattributedRuleBlock r

-- | @object_declaration@ (generator @:476-481@): the category comes from the
-- mutation-restored @blawxCategoryName@, the object from the @object_name@
-- field. Witness: bird's @sec_5__span_pingu_section@ stores @penguin(pingu).@
objectDeclBlock :: BObjectDecl -> Text
objectDeclBlock d = bNameText d.bodCategory <> "(" <> bNameText d.bodName <> ")"

-- | @overrules@ (generator @:272-295@):
-- @blawx_defeated(\<defeated\>,\<Q…\>) :- holds(\<defeating\>,\<P…\>)@.
--
-- __The comma after each section ref is unconditional__ — the generator writes
-- @\"blawx_defeated(\" + rule + \",\"@ before the loop, so a payload that
-- 'deconstructTerm' flattens to nothing emits the degenerate
-- @blawx_defeated(sec,)@. That differs from @holds@\/@according_to@, which
-- build one list and join it, and it is reproduced rather than repaired (R10).
--
-- Witness: bird's @sec_3_section@ stores
-- @blawx_defeated(sec_2_section,flies,A) :- holds(sec_3_section,-flies,A).@
overrulesBlock :: BOverrule -> Text
overrulesBlock o =
  "blawx_defeated(" <> renderDocAtom o.bovDefeated <> ","
    <> commaTrimmed (deconstructTerm (conclusionText o.bovDefeatedStmt))
    <> ") :- holds(" <> renderDocAtom o.bovDefeating <> ","
    <> commaTrimmed (deconstructTerm (conclusionText o.bovDefeatingStmt))
    <> ")"

-- | @unattributed_rule@ (generator @:217-241@): conclusion members joined
-- @\",\\n\"@, then the literal @\" :- \\n\"@ — trailing space included, as the
-- generator writes it — then the conditions, then the period. The space is
-- removed later, at workspace level, by 'scrubTrailingBlanks'; see there.
--
-- An empty conclusion list therefore begins the block @\" :- \\n\"@ and an
-- empty condition list ends it @\" :- \\n.\"@. Both are reproduced.
unattributedRuleBlock :: BURule -> Text
unattributedRuleBlock r =
  Text.intercalate ",\n" (map renderGoal r.burConclusion)
    <> " :- \n"
    <> Text.intercalate ",\n" (map renderGoal r.burConditions)
    <> "."

-- | The text a conclusion's own block generates, which is what the generator
-- hands to @deconstruct_term@.
conclusionText :: BConclusion -> Text
conclusionText c = (if c.bcSign then "" else "-") <> atomApp c.bcPred c.bcArgs

-- | The generator's accumulation loops: @code += parameters[i].trim()@ with a
-- @\",\"@ between.
commaTrimmed :: [Text] -> Text
commaTrimmed = Text.intercalate "," . map Text.strip

-- ---------------------------------------------------------------------------
-- Declaration blocks: the 44-line templates
-- ---------------------------------------------------------------------------

-- | What the four declaration variants share, extracted from their block
-- fields: 3 header lines + the pieces the 21 @#pred@ lines and 20 frame
-- axioms are assembled from. 3 + 21 + 20 = 44 lines exactly (R10).
data DeclVariant = MkDeclVariant
  { dvHeader :: ![Text]  -- ^ ontology fact, @*_nlg@ fact, @:- dynamic@ (in that order)
  , dvName   :: !Text    -- ^ the predicate atom
  , dvArgs   :: !Text    -- ^ @\"X\"@ \/ @\"X,Y\"@ \/ @\"Y,X\"@ \/ @\"A,B,…\"@
  , dvNlg    :: !Text    -- ^ the trimmed, escaped NLG sentence with @\@(V)@ slots
  , dvNegDefeatedFull :: !Bool
    -- ^ 'True' (category only): the negative @blawx_defeated@ @#pred@ keeps
    -- "it is not the case that" — quirk 1 in the module header
  }

-- | @new_category_declaration@ (generator 1082–1159; life_act L0–L43).
categoryVariant :: BCategoryDecl -> DeclVariant
categoryVariant d =
  MkDeclVariant
    { dvHeader =
        [ "blawx_category(" <> n <> ")."
        , "blawx_category_nlg(" <> n <> ",\"" <> d.bcPrefix <> "\",\"" <> d.bcPostfix <> "\")."
        , ":- dynamic " <> n <> "/1."
        ]
    , dvName = n
    , dvArgs = "X"
    , dvNlg  = Text.strip (escQuote d.bcPrefix <> " @(X) " <> escQuote d.bcPostfix)
    , dvNegDefeatedFull = True
    }
 where
  n = bNameText d.bcName

-- | @new_attribute_declaration@, both arms (generator 919–1078; life_act
-- L44–L87 boolean, L88–L131 value).
attributeVariant :: BAttributeDecl -> DeclVariant
attributeVariant d = case d.baType of
  BVBoolean ->
    MkDeclVariant
      { dvHeader =
          [ "blawx_attribute(" <> cat <> "," <> n <> ",boolean)."
          , "blawx_attribute_nlg(" <> n <> ",not_applicable,\"" <> d.baPrefix
              <> "\",not_applicable,\"" <> d.baPostfix <> "\")."
          , ":- dynamic " <> n <> "/1."
          ]
      , dvName = n
      , dvArgs = "X"
      , dvNlg  = Text.strip (escQuote d.baPrefix <> " @(X) " <> escQuote d.baPostfix)
      , dvNegDefeatedFull = False
      }
  ty ->
    MkDeclVariant
      { dvHeader =
          [ "blawx_attribute(" <> cat <> "," <> n <> "," <> renderValueType ty <> ")."
          , "blawx_attribute_nlg(" <> n <> "," <> orderAtom <> ",\"" <> d.baPrefix
              <> "\",\"" <> d.baInfix <> "\",\"" <> d.baPostfix <> "\")."
          , ":- dynamic " <> n <> "/2."
          ]
      , dvName = n
      , dvArgs = case d.baOrder of BOrderOV -> "X,Y"; BOrderVO -> "Y,X"
        -- NLG placeholders stay @(X) then @(Y) regardless of order; only the
        -- argument positions swap (generator 934–941).
      , dvNlg  = Text.strip
          (escQuote d.baPrefix <> " @(X) " <> escQuote d.baInfix
             <> " @(Y) " <> escQuote d.baPostfix)
      , dvNegDefeatedFull = False
      }
 where
  n = bNameText d.baName
  cat = bNameText d.baCategory
  orderAtom = renderNlgOrder d.baOrder

-- | @relationship_declaration@ (generator 1339–1448). Argument variables are
-- @A@–@J@ in order (1371); note quirk 4: the postfix NLG slot is NOT escaped.
relationshipVariant :: BRelationshipDecl -> DeclVariant
relationshipVariant d =
  MkDeclVariant
    { dvHeader =
        [ "blawx_relationship(" <> n <> ","
            <> Text.intercalate "," (map renderValueType d.brTypes) <> ")."
        , "blawx_relationship_nlg(" <> n <> ","
            <> Text.concat [ "\"" <> p <> "\"," | p <- d.brPrefixes ]
            <> "\"" <> d.brPostfix <> "\")."
        , ":- dynamic " <> n <> "/" <> Text.textShow arity <> "."
        ]
    , dvName = n
    , dvArgs = Text.intercalate "," vars
    , dvNlg  = Text.strip
        (Text.concat [ escQuote p <> " @(" <> v <> ") " | (p, v) <- zip d.brPrefixes vars ]
           <> d.brPostfix)
    , dvNegDefeatedFull = False
    }
 where
  n = bNameText d.brName
  arity = length d.brTypes
  vars = take arity ["A","B","C","D","E","F","G","H","I","J"]

-- | Assemble the 44 lines of a declaration block.
declarationBlock :: DeclVariant -> Text
declarationBlock v =
  Text.intercalate "\n" (v.dvHeader <> predLines v <> frameAxioms v)

-- | The 21 @#pred@ NLG annotations, in generator order.
predLines :: DeclVariant -> [Text]
predLines v =
  [ "#pred " <> goal <> " :: '" <> nlg <> "'."
  , "#pred holds(user," <> flat <> ") :: 'it is provided as a fact that " <> nlg <> "'."
  , "#pred holds(user,-" <> flat <> ") :: 'it is provided as a fact that it is not the case that " <> nlg <> "'."
  , "#pred holds(Z," <> flat <> ") :: 'the conclusion in @(Z) that " <> nlg <> " holds'."
  , "#pred holds(Z,-" <> flat <> ") :: 'the conclusion in @(Z) that it is not the case that " <> nlg <> " holds'."
  , "#pred according_to(Z," <> flat <> ") :: 'according to @(Z), " <> nlg <> "'."
  , "#pred according_to(Z,-" <> flat <> ") :: 'according to @(Z), it is not the case that " <> nlg <> "'."
  , "#pred blawx_defeated(Z," <> flat <> ") :: 'the conclusion in @(Z) that " <> nlg <> " is defeated'."
  , "#pred blawx_defeated(Z,-" <> flat <> ") :: 'the conclusion in @(Z) that " <> negDefeated <> " is defeated'."
  , "#pred blawx_initially(" <> goal <> ") :: 'that " <> nlg <> " holds initially'."
  , "#pred blawx_initially(-" <> goal <> ") :: 'that it is not the case that " <> nlg <> " holds initially'."
  , "#pred blawx_ultimately(" <> goal <> ") :: 'that " <> nlg <> " holds ultimately'."
  , "#pred blawx_ultimately(-" <> goal <> ") :: 'that it is not the case that " <> nlg <> " holds ultimately'."
  , "#pred blawx_as_of(" <> goal <> ",T) :: 'that " <> nlg <> " holds at @(T)'."
  , "#pred blawx_as_of(-" <> goal <> ",T) :: 'that it is not the case that " <> nlg <> " holds at @(T)'."
  , "#pred blawx_during(T1," <> goal <> ",T2) :: 'that " <> nlg <> " held between @(T1) and @(T2)'."
  , "#pred blawx_during(T1,-" <> goal <> ",T2) :: 'that it is not the case that " <> nlg <> " held between @(T1) and @(T2)'."
  , "#pred blawx_becomes(" <> goal <> ",T) :: 'that " <> nlg <> " became true at @(T)'."
  , "#pred blawx_becomes(-" <> goal <> ",T) :: 'that it is not the case that " <> nlg <> " became true at @(T)'."
  , "#pred blawx_not_interrupted(Start," <> goal <> ",End) :: '" <> nlg <> " remained the case between @(Start) and @(End)'."
  , "#pred blawx_not_interrupted(Start,-" <> goal <> ",End) :: 'it is not the case that " <> nlg <> " remained the case between @(Start) and @(End)'."
  ]
 where
  goal = v.dvName <> "(" <> v.dvArgs <> ")"
  flat = v.dvName <> "," <> v.dvArgs
  nlg  = v.dvNlg
  negDefeated  -- quirk 1
    | v.dvNegDefeatedFull = "it is not the case that " <> nlg
    | otherwise           = nlg

-- | The 20 temporal frame axioms, in generator order, with the generator's
-- exact (and deliberately inconsistent) micro-spacing. @p@ = the positive
-- goal, @n@ = its @-@-prefixed form. Quirks 2 and 3 (module header) live in
-- the last of the "During Positive" and "During Negative" quartets.
frameAxioms :: DeclVariant -> [Text]
frameAxioms v =
  [ -- not interrupted: between / before-end / before-eot / ever (8)
    "blawx_not_interrupted(datetime(Start)," <> p <> ",datetime(End)) :- Start \\= bot, End \\= eot, findall(Time,blawx_becomes(" <> n <> ",datetime(Time)),Times),blawx_list_not_between(Times,Start,End)."
  , "blawx_not_interrupted(datetime(Start)," <> n <> ",datetime(End)) :- Start \\= bot, End \\= eot, findall(Time,blawx_becomes(" <> p <> ",datetime(Time)),Times),blawx_list_not_between(Times,Start,End)."
  , "blawx_not_interrupted(datetime(bot)," <> p <> ",datetime(End)) :- End \\= eot, findall(Time,blawx_becomes(" <> n <> ",datetime(Time)),Times),blawx_list_not_before(Times,End)."
  , "blawx_not_interrupted(datetime(bot)," <> n <> ",datetime(End)) :- End \\= eot, findall(Time,blawx_becomes(" <> p <> ",datetime(Time)),Times),blawx_list_not_before(Times,End)."
  , "blawx_not_interrupted(datetime(Start)," <> p <> ",datetime(eot)) :- Start \\= bot, findall(Time,blawx_becomes(" <> n <> ",datetime(Time)),Times),blawx_list_not_after(Times,Start)."
  , "blawx_not_interrupted(datetime(Start)," <> n <> ",datetime(eot)) :- Start \\= bot, findall(Time,blawx_becomes(" <> p <> ",datetime(Time)),Times),blawx_list_not_after(Times,Start)."
  , "blawx_not_interrupted(datetime(bot)," <> p <> ",datetime(eot)) :- blawx_initially(" <> p <> "), blawx_ultimately(" <> p <> "), findall(Time,blawx_becomes(" <> n <> ",datetime(Time)),[])."
  , "blawx_not_interrupted(datetime(bot)," <> n <> ",datetime(eot)) :- blawx_initially(" <> n <> "), blawx_ultimately(" <> n <> "), findall(Time,blawx_becomes(" <> p <> ",datetime(Time)),[])."
    -- as of (4); note the comma-tight @Time,blawx_not_interrupted@
  , "blawx_as_of(" <> p <> ",datetime(Time)) :- blawx_initially(" <> p <> "), BeforeT #< Time,blawx_not_interrupted(datetime(bot)," <> p <> ",datetime(BeforeT))."
  , "blawx_as_of(" <> p <> ",datetime(Time)) :- blawx_becomes(" <> p <> ",datetime(BeforeT)),BeforeT #< Time,blawx_not_interrupted(datetime(BeforeT)," <> p <> ",datetime(Time))."
  , "blawx_as_of(" <> n <> ",datetime(Time)) :- blawx_initially(" <> n <> "), BeforeT #< Time,blawx_not_interrupted(datetime(bot)," <> n <> ",datetime(BeforeT))."
  , "blawx_as_of(" <> n <> ",datetime(Time)) :- blawx_becomes(" <> n <> ",datetime(BeforeT)),BeforeT #< Time,blawx_not_interrupted(datetime(BeforeT)," <> n <> ",datetime(Time))."
    -- during positive: both / end / start / neither (4)
  , "blawx_during(datetime(Start)," <> p <> ",datetime(End)) :- blawx_becomes(" <> p <> ",datetime(Start)), blawx_becomes(" <> n <> ",datetime(End)), Start #< End, blawx_not_interrupted(datetime(Start)," <> p <> ",datetime(End))."
  , "blawx_during(datetime(bot)," <> p <> ",datetime(End)) :- blawx_initially(" <> p <> "), blawx_becomes(" <> n <> ",datetime(End)), blawx_not_interrupted(datetime(bot)," <> p <> ",datetime(End))."
  , "blawx_during(datetime(Start)," <> p <> ",datetime(eot)) :- blawx_ultimately(" <> p <> "), blawx_becomes(" <> n <> ",datetime(Start)), blawx_not_interrupted(datetime(Start)," <> p <> ",datetime(eot))."
    -- quirk 2: the spurious, self-contradictory becomes-goal (generator 997)
  , "blawx_during(datetime(bot)," <> p <> ",datetime(eot)) :- blawx_initially(" <> p <> "), blawx_ultimately(" <> p <> "), blawx_becomes(" <> n <> ",datetime(Start)), blawx_not_interrupted(datetime(bot)," <> p <> ",datetime(eot))."
    -- during negative: both / end / start / neither (4)
  , "blawx_during(datetime(Start)," <> n <> ",datetime(End)) :- blawx_becomes(" <> n <> ",datetime(Start)), blawx_becomes(" <> p <> ",datetime(End)), Start #< End, blawx_not_interrupted(datetime(Start)," <> n <> ",datetime(End))."
  , "blawx_during(datetime(bot)," <> n <> ",datetime(End)) :- blawx_initially(" <> n <> "), blawx_becomes(" <> p <> ",datetime(End)), blawx_not_interrupted(datetime(bot)," <> n <> ",datetime(End))."
  , "blawx_during(datetime(Start)," <> n <> ",datetime(eot)) :- blawx_ultimately(" <> n <> "), blawx_becomes(" <> p <> ",datetime(Start)), blawx_not_interrupted(datetime(Start)," <> n <> ",datetime(eot))."
    -- quirk 3: NOT sign-flipped — stays -p where the mirror needs p (generator 1006)
  , "blawx_during(datetime(bot)," <> n <> ",datetime(eot)) :- blawx_initially(" <> n <> "), blawx_ultimately(" <> n <> "), blawx_becomes(" <> n <> ",datetime(Start)), blawx_not_interrupted(datetime(bot)," <> n <> ",datetime(eot))."
  ]
 where
  p = v.dvName <> "(" <> v.dvArgs <> ")"
  n = "-" <> p

-- ---------------------------------------------------------------------------
-- The attributed-rule triple
-- ---------------------------------------------------------------------------

-- | The defeasibility triple (generator 1168–1241): @according_to@ rule,
-- @holds@ bridge, bare-predicate rule — with the flattened conclusion
-- (@deconstruct_term@), the exact @% BLAWX CHECK DUPLICATES@ dedup markers,
-- one blank line between the three rules, and the two-space indent on the
-- third rule (Blockly @statementToCode@ leaking through; byte-significant).
ruleTriple :: BRule -> Text
ruleTriple r =
  firstRule <> "\n\n" <> secondRule <> "\n\n" <> thirdRule
 where
  -- The section reaches the s(CASP) only through doc_selector's generator arm,
  -- which lowercases it; see 'renderDocAtom'. Identical bytes for every ref
  -- Mode-A export builds.
  sec  = renderDocAtom r.brSection
  c    = r.brConclusion
  sign = if c.bcSign then "" else "-"
  -- deconstruct_term: functor (sign-prefixed), then its args, comma-joined,
  -- each trimmed
  flat = Text.intercalate "," (sign <> bNameText c.bcPred : map renderTerm c.bcArgs)
  unflat = sign <> atomApp c.bcPred c.bcArgs
  -- conditions joined ",\n", first on the head line; an empty condition list
  -- reproduces the generator's own degenerate ") :- ." (Lower never emits one:
  -- the category guard is always first)
  firstRule =
    "according_to(" <> sec <> "," <> flat <> ") :- "
      <> Text.intercalate ",\n" (map condText r.brConditions) <> "."
  -- The applicability injection (generator :1188-1194), and ONLY here. It
  -- keys on the block IMAGE — a condition whose type is literally
  -- @new_object_category@ — not on the semantic category, because
  -- "L4.Blawx.EmitXml" images our own category goals as @object_category@,
  -- which the generator does not treat as a trigger. Guarding on
  -- 'BGNewObjectCategory' is what states that.
  --
  -- Byte-stability: 'L4.Blawx.Lower' sets 'brInapplicable' 'False' AND never
  -- builds a 'BGNewObjectCategory', so both conjuncts fail on every P1/P3
  -- golden and 'firstRule' is character-identical.
  --
  -- The guard goes AFTER the condition it belongs to. It went BEFORE all of
  -- them until Blawx commit c9195be ("change order of applies clauses"), which
  -- is why bird's own stored sec_5 encoding disagrees with this — that
  -- encoding predates the commit and is one of the stale ones P5-2 warns
  -- about, not counter-evidence.
  condText g@(BGNewObjectCategory _ obj)
    | r.brInapplicable =
        renderGoal g <> ",\nblawx_applies(" <> sec <> "," <> Text.strip (renderTerm obj) <> ")"
  condText g = renderGoal g
  secondRule =
    "% BLAWX CHECK DUPLICATES\n"
      <> "holds(" <> sec <> "," <> flat <> ") :- according_to(" <> sec <> "," <> flat <> ")"
      <> (if r.brDefeasible
            then ", not blawx_defeated(" <> sec <> "," <> flat <> ")"
            else "")
      <> "."
  thirdRule =
    "% BLAWX CHECK DUPLICATES\n"
      <> "  " <> unflat <> " :- holds(" <> sec <> "," <> flat <> ")."

-- ---------------------------------------------------------------------------
-- Goals, terms, arithmetic
-- ---------------------------------------------------------------------------

-- | One condition-position goal (emit-plan §4). The @findall@ three-space gap
-- after the first @ , @ is the Blockly statement indent leaking through
-- (generator 882) and is byte-significant.
renderGoal :: BGoal -> Text
renderGoal = \case
  BGCall True  pr args -> atomApp pr args
  BGCall False pr args -> "-" <> atomApp pr args
  BGNaf pr args        -> "not " <> atomApp pr args
  BGCompare op x y ->
    "blawx_comparison(" <> renderTerm x <> "," <> cmpAtom op <> "," <> renderTerm y <> ")"
  BGUnify x y -> renderTerm x <> " = " <> renderTerm y
  BGDiseq x y -> "blawx_diseq(" <> renderTerm x <> "," <> renderTerm y <> ")"
  BGIs (MkBVar out) e -> out <> " is " <> renderArith e
  BGFindall (MkBVar tmpl) body (MkBVar out) ->
    -- v1 bodies are single-goal by construction (Lower factors multi-goal
    -- bodies through an auxiliary predicate); the "," join below is for
    -- totality, not fidelity
    "findall(" <> tmpl <> " ,   "
      <> Text.intercalate "," (map renderGoal body)
      <> " , " <> out <> ")"
  BGAggregate fn (MkBVar list) (MkBVar out) ->
    aggAtom fn <> "_blawx_list(" <> list <> " , " <> out <> ")"
  -- The P5 import extension; "L4.Blawx.Lower" reaches none of these.
  BGApplies sec t ->
    "blawx_applies(" <> renderDocAtom sec <> "," <> renderTerm t <> ")"
  -- holds/according_to build ONE parameter list — the section ref then the
  -- deconstructed payload — and join it, so a paren-free payload yields the
  -- 1-ary holds(sec) rather than overrules' degenerate trailing comma.
  BGHolds sec g ->
    "holds(" <> commaTrimmed (renderDocAtom sec : deconstructTerm (renderGoal g)) <> ")"
  BGAccordingTo sec g ->
    "according_to(" <> commaTrimmed (renderDocAtom sec : deconstructTerm (renderGoal g)) <> ")"
  BGNegated BNegClassical g -> "-" <> Text.strip (renderGoal g)
  BGNegated BNegDefault   g -> "not " <> Text.strip (renderGoal g)
  -- Byte-identical to BGCall True; the constructors differ only in their XML
  -- image and in whether the applicability injection fires. See the IR.
  BGNewObjectCategory cat t -> bNameText cat <> "(" <> renderTerm t <> ")"

cmpAtom :: BCmpOp -> Text
cmpAtom = \case
  BEq  -> "eq"
  BNeq -> "neq"
  BGt  -> "gt"
  BGte -> "gte"
  BLt  -> "lt"
  BLte -> "lte"

aggAtom :: BAggFn -> Text
aggAtom = \case
  BCount   -> "count"
  BSum     -> "sum"
  BAverage -> "average"
  BMin     -> "min"
  BMax     -> "max"

-- | A 'Rational' in __arithmetic__ position. Integral: the @number_value@
-- field's text, as 'renderRational'. Non-integral: the only block image is a
-- @math_operation@ division of two @number_value@ fields, i.e.
-- @( num \/ den )@ — never the bare @num\/den@ text, which no workspace can
-- produce. Unreachable today (R7 gate, as above); this is the form the gate
-- would have to emit if it were lifted.
renderArithNum :: Rational -> Text
renderArithNum q
  | denominator q == 1 = Text.textShow (numerator q)
  | otherwise =
      "( " <> Text.textShow (numerator q) <> " / " <> Text.textShow (denominator q) <> " )"

-- | Arithmetic in the generator's image. Every binary node renders as
-- @( left op right )@ — one space immediately inside each paren — because
-- @sCASP['math_operation']@ concatenates exactly
-- @"( " + left + " " + text2math(op) + " " + right + " )"@ (generator
-- 557-563) with operators @+ - * \/@ from @text2math@ (generator 69-82), and
-- Blockly's @valueToCode@ adds no further parens: both operand sites pass
-- @ORDER_ATOMIC@, the block returns @ORDER_ATOMIC@ and @ORDER_OVERRIDES@ is
-- empty (generator 12-15), so the ATOMIC-ATOMIC carve-out fires. Exactly one
-- paren layer per node; association is carried entirely by the parens and is
-- never reassociated.
--
-- Blawx has __no unary-negation block__: the complete @output: "Number"@
-- inventory is @number_value@, @math_operation@ and the two unimplemented
-- @*_element@ stubs (which emit the placeholder @\'...\'@ and are commented
-- out of the toolbox), and @math_operation@'s dropdown is
-- @add@\/@sub@\/@mul@\/@div@ only (@blawx-blocks.js:1102-1121@). So 'BANeg'
-- takes two UI-expressible images: a negated literal folds into a signed
-- @number_value@ field, and every other negation emits the @math_operation@
-- @( 0 - e )@.
--
-- __Neither arm is exercised by anything__, and not merely by no seed:
-- 'L4.Relational.IR.RANeg' has no construction site anywhere in the tree
-- (it is only pattern-matched, in @Blawx\/Lower.hs@ and
-- @Relational\/Debug.hs@), so no L4 source can reach 'BANeg' today — a
-- negated literal arrives already folded as a negative 'BANum' (measured:
-- @x PLUS -3@ emits @Tmp is ( A + -3 )@). Both arms ship on the block
-- evidence, as the form the images would have to take, not on coverage.
renderArith :: BArith -> Text
renderArith = \case
  BANum q          -> renderArithNum q
  BAVar (MkBVar v) -> v
  BANeg (BANum q)  -> renderArithNum (negate q)
  BANeg e          -> "( 0 - " <> renderArith e <> " )"
  BABin op l r     ->
    "( " <> renderArith l <> " " <> opText op <> " " <> renderArith r <> " )"
 where
  opText = \case
    BAdd -> "+"
    BSub -> "-"
    BMul -> "*"
    BDiv -> "/"

-- ---------------------------------------------------------------------------
-- Shared
-- ---------------------------------------------------------------------------

-- | @p(t1,…,tn)@, comma-tight; a zero-argument predicate is the bare atom.
atomApp :: BName -> [BTerm] -> Text
atomApp p = \case
  []   -> bNameText p
  args -> bNameText p <> "(" <> Text.intercalate "," (map renderTerm args) <> ")"

-- | @'@ → @\'@, applied inside @#pred@ NLG strings only (the @*_nlg@ facts
-- carry the raw slot text).
escQuote :: Text -> Text
escQuote = Text.replace "'" "\\'"
