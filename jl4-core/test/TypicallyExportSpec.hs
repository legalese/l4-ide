{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE OverloadedRecordDot #-}

-- | What each interchange backend does with a @TYPICALLY@
-- (@specs\/todo\/TYPICALLY-ONE-BEHAVIOUR-SPEC.md@ ruling T5, work item W9).
--
-- The rule is "map it, or say you did not". These tests run each lowering over
-- small modules that differ in one thing, and assert on the lowering's own
-- output, so nothing here can drift from what @l4 export@ writes. The black-box
-- tests (@jl4\/tests-cli@) pin the wording a user reads; these pin the contract.
--
-- __The computed-default cases.__ A @TYPICALLY@ is a literal (HAIRCUT, ruled
-- 2026-10-12, withdrew expression defaults), so no source text produces any
-- other shape. Each backend still has an arm for one, and this is the only place
-- it is run: 'withComputedDefaults' rewrites every literal default of a CHECKED
-- module into an expression (@a PLUS 1@) after the fact, and each backend is
-- asked what it does. Each answer is "maps it", "prints it in its note" or
-- "refuses it"; none is "drops it".
module TypicallyExportSpec (spec) where

import Test.Hspec

import Data.Either (isLeft, isRight)
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as Text

import L4.API.VirtualFS
  ( ResolvedImport (..), TypeCheckWithDepsResult (..), checkWithImports, vfsFromList )
import L4.Annotation (emptyAnno)
import L4.Blawx.Emit (renderPlDumpWith)
import L4.Blawx.Lower (lowerBlawx)
import L4.Bpmn.Lower (bpmnDefaultNotes)
import qualified L4.Catala.Emit as CatalaEmit
import qualified L4.Catala.Lower as Catala
import L4.Dmn.IR (Drg (..), DmnFlavor (..), UndeclaredImport (..), UndeclaredReader (..), dmnReport)
import L4.Dmn.Lower
  ( DmnLowerOptions (..), ImportedModule (..), checkerClauseMatrixRanges, checkerMissingMatchRanges
  , defaultDmnLowerOptions, embeddedLibraryModule, lowerModule, resolveMaybePredicates )
import L4.Dmn.Markdown (markdownReport)
import qualified L4.Docassemble.Lower as Docassemble
import L4.Interchange.Fidelity (FidelityNote (..), FidelityReport (..), FidelitySeverity (..))
import L4.Interchange.Typically
  ( DefaultKind (..), DefaultSite (..), classifyDefault
  , describeDefault, describeSite, isLiteralDefault, moduleDefaultSites )
import qualified L4.OpenFisca.Emit as OpenFisca
import qualified L4.OpenFisca.Lower as OpenFisca
import L4.Relational.IR (RelProgram (..), renderLowerError)
import qualified L4.Relational.Lower as Relational
import L4.StateGraph (StateGraph (..), extractStateGraphs)
import L4.Syntax
import qualified L4.TypeCheck as TC
import L4.TypeCheck.Types (Severity (..))
import qualified L4.Yscript.Lower as Yscript

-- ---------------------------------------------------------------------------
-- Harness
-- ---------------------------------------------------------------------------

-- | Typecheck a snippet. A module L4 rejects is a broken fixture, never the
-- thing under test, so it fails loudly here and not in an assertion further on.
-- The two export-publication refusals are stepped over for the reason
-- 'BlawxAssumeSpec' gives: they are about publishing a web API.
-- The errors that say TYPICALLY and WITHAL have been removed are stepped over
-- too: the checker goes on as if the default had been kept, and the exporters
-- under test read those defaults until the change that removes them from the
-- exporters (a source that carries one is refused before it reaches an exporter).
checked :: Text -> TypeCheckWithDepsResult
checked = checkedIn []

-- | The same, for a module that imports others, given as (module name, source).
checkedIn :: [(Text, Text)] -> Text -> TypeCheckWithDepsResult
checkedIn files src = case checkWithImports (vfsFromList files) src of
  Left errs -> error ("source failed to parse: " <> show errs)
  Right r
    | errs@(_ : _) <-
        [ e | e <- r.tcdErrors, TC.severity e == SError
            , not (TC.isExportPublicationRefusal e.kind)
            , not (TC.isTypicallyRemoval e.kind) ] ->
        error ("source failed to typecheck: "
                 <> Text.unpack (Text.unlines (concatMap TC.prettyCheckErrorWithContext errs)))
    | otherwise -> r

moduleOf :: Text -> Module Resolved
moduleOf = (.tcdModule) . checked

-- | The modules a checked module imports, as @l4 export@ hands them to a backend.
importsOf :: TypeCheckWithDepsResult -> [Module Resolved]
importsOf tc = [ ri.riTypeChecked.program | ri <- tc.tcdResolvedImports ]

-- | The same, as the DMN lowering takes them.
importedModulesOf :: TypeCheckWithDepsResult -> [ImportedModule]
importedModulesOf tc =
  [ MkImportedModule
      { imModule             = ri.riTypeChecked.program
      , imSubstitution       = ri.riTypeChecked.substitution
      , imMissingMatchRanges = checkerMissingMatchRanges ri.riTypeChecked.errors
      , imClauseMatrixRanges = checkerClauseMatrixRanges ri.riTypeChecked.errors
      , imChecks             = True
      }
  | ri <- tc.tcdResolvedImports ]

-- | Rewrite every @TYPICALLY@ into an expression: a number @n@ becomes @n PLUS 1@
-- and anything else @IF d THEN d ELSE d@. The checker refuses both.
withComputedDefaults :: Module Resolved -> Module Resolved
withComputedDefaults = withDefaultsAs bump
 where
  bump e = case e of
    Lit _ (NumericLit _ _) -> Plus emptyAnno e (Lit emptyAnno (NumericLit emptyAnno 1))
    other                  -> IfThenElse emptyAnno other other other

-- | Replace every @TYPICALLY@ by what the function makes of it.
withDefaultsAs :: (Expr Resolved -> Expr Resolved) -> Module Resolved -> Module Resolved
withDefaultsAs bump (MkModule ann uri section) = MkModule ann uri (goSection section)
 where
  goSection (MkSection a n aka mgiven decls) =
    MkSection a n aka (fmap goGiven mgiven) (map goDecl decls)
  goGiven (MkGivenSig a otns) = MkGivenSig a (map goOtn otns)
  goOtn (MkOptionallyTypedName a n ty d) = MkOptionallyTypedName a n ty (fmap bump d)
  goDecl = \case
    Decide a (MkDecide da (MkTypeSig ta g gv) af body) ->
      Decide a (MkDecide da (MkTypeSig ta (goGiven g) gv) af body)
    Assume a (MkAssume aa ts af ty d) -> Assume a (MkAssume aa ts af ty (fmap bump d))
    Declare a (MkDeclare da ts af (RecordDecl ra con fields)) ->
      Declare a (MkDeclare da ts af
        (RecordDecl ra con [ MkTypedName fa n ty (fmap bump d) m | MkTypedName fa n ty d m <- fields ]))
    Declare a (MkDeclare da ts af (EnumDecl ea cons)) ->
      Declare a (MkDeclare da ts af
        (EnumDecl ea [ MkConDecl ca c [ MkTypedName fa n ty (fmap bump d) m | MkTypedName fa n ty d m <- fields ]
                     | MkConDecl ca c fields <- cons ]))
    Section a s -> Section a (goSection s)
    other -> other

sitesOf :: Module Resolved -> [DefaultSite]
sitesOf = moduleDefaultSites

-- | A lowering that must succeed: a failure is a broken fixture, reported with
-- its reasons, not an incomplete pattern.
succeeds :: Either [Text] a -> a
succeeds = either (\es -> error ("expected success, got: " <> Text.unpack (Text.intercalate "; " es))) id

-- | A lowering that must refuse, with its reasons.
refuses :: Show a => Either [Text] a -> [Text]
refuses = either id (\a -> error ("expected a refusal, got: " <> show a))

-- ---------------------------------------------------------------------------
-- Sources
-- ---------------------------------------------------------------------------

-- | One of each place a @TYPICALLY@ can sit.
fourPlaces :: Text
fourPlaces = Text.unlines
  [ "DECLARE Config HAS"
  , "    timeout IS A NUMBER TYPICALLY 30"
  , "    retries IS A NUMBER"
  , ""
  , "§ `Rates`"
  , "    GIVEN rate IS A NUMBER TYPICALLY 3"
  , ""
  , "ASSUME allowance IS A NUMBER TYPICALLY 100"
  , ""
  , "@export Budget"
  , "GIVEN c IS A Config"
  , "      factor IS A NUMBER TYPICALLY 2"
  , "GIVETH A NUMBER"
  , "`budget` c factor MEANS (c's timeout) TIMES (c's retries) TIMES rate TIMES factor PLUS allowance"
  ]

-- | What Blawx admits: a defaulted record field and a defaulted rule GIVEN. (A
-- scalar section GIVEN or ASSUME has no category subject there and is refused
-- before it could carry anything, so 'fourPlaces' cannot reach the emitter.)
blawxSrc :: Text
blawxSrc = Text.unlines
  [ "DECLARE Config HAS"
  , "    timeout IS A NUMBER TYPICALLY 30"
  , "    retries IS A NUMBER"
  , ""
  , "@export Budget for a configuration"
  , "GIVEN c IS A Config"
  , "      rate IS A NUMBER TYPICALLY 3"
  , "GIVETH A NUMBER"
  , "`budget` c rate MEANS (c's timeout) TIMES (c's retries) TIMES rate"
  ]

-- | A sum type whose constructor's field carries a TYPICALLY, read by an exported
-- decision. The fifth place a default can sit: it is not a record field, no selector
-- names it, and a survey that walked records only never saw it.
conFieldSrc, conFieldDecl, conFieldBpmnSrc :: Text
conFieldDecl = Text.unlines
  [ "DECLARE Shape IS ONE OF"
  , "  Circle HAS radius IS A NUMBER TYPICALLY 1"
  , "  Square HAS side IS A NUMBER"
  , ""
  ]
conFieldSrc = conFieldDecl <> Text.unlines
  [ "@export default the area"
  , "GIVEN s IS A Shape"
  , "GIVETH A NUMBER"
  , "DECIDE `the area` IS"
  , "  CONSIDER s"
  , "  WHEN Circle r THEN r TIMES r TIMES 3"
  , "  WHEN Square x THEN x TIMES x"
  ]
conFieldBpmnSrc = conFieldDecl <> Text.unlines
  [ "DECLARE Actor IS ONE OF Member"
  , "DECLARE Action IS ONE OF pay"
  , ""
  , "GIVEN s IS A Shape"
  , "GIVETH A DEONTIC Actor Action"
  , "`the duty` s MEANS"
  , "    PARTY Member"
  , "    MUST pay"
  , "    WITHIN 14"
  ]

-- | A decision with rule GIVENs and record fields that are defaulted, one of
-- the GIVENs with an enum default.
openFiscaSrc :: Text
openFiscaSrc = Text.unlines
  [ "DECLARE Status IS ONE OF single, married"
  , ""
  , "DECLARE Claimant HAS"
  , "    income IS A NUMBER"
  , "    `hours a week` IS A NUMBER TYPICALLY 40"
  , "    `is resident` IS A BOOLEAN TYPICALLY TRUE"
  , ""
  , "@export Allowance for a claimant"
  , "GIVEN c IS A Claimant"
  , "      period IS A STRING"
  , "      status IS A Status TYPICALLY married"
  , "      rate IS A NUMBER TYPICALLY 3"
  , "      label IS A STRING TYPICALLY \"standard\""
  , "GIVETH A NUMBER"
  , "allowance c period status rate label MEANS"
  , "  IF c's `is resident` AND (c's `hours a week`) >= 20"
  , "  THEN CONSIDER status"
  , "         WHEN single THEN c's income"
  , "         OTHERWISE (c's income) * rate"
  , "  ELSE 0"
  ]

-- | A bare scalar decision, for the lowerings that take a rule's GIVEN.
ruleGivenSrc :: Text
ruleGivenSrc = Text.unlines
  [ "@export the scaled amount"
  , "GIVEN rate IS A NUMBER TYPICALLY 3"
  , "      base IS A NUMBER"
  , "GIVETH A NUMBER"
  , "scaled MEANS base TIMES rate"
  ]

-- | Two exported decisions that read one input and disagree about its default.
conflictSrc :: Text
conflictSrc = Text.unlines
  [ "@export Scaled amount"
  , "GIVEN base IS A NUMBER"
  , "      rate IS A NUMBER TYPICALLY 3"
  , "GIVETH A NUMBER"
  , "scaled base rate MEANS base * rate"
  , ""
  , "@export Capped amount"
  , "GIVEN base IS A NUMBER"
  , "      rate IS A NUMBER TYPICALLY 5"
  , "GIVETH A NUMBER"
  , "capped base rate MEANS (base * rate) - 1"
  ]

-- | A household whose members are a role, with a default written on the field.
listFieldSrc :: Text
listFieldSrc = Text.unlines
  [ "DECLARE Person HAS salary IS A NUMBER"
  , "DECLARE Household HAS members IS A LIST OF Person TYPICALLY EMPTY"
  , ""
  , "@export Total"
  , "GIVEN h IS A Household"
  , "      period IS A STRING"
  , "GIVETH A NUMBER"
  , "`total` h period MEANS 1"
  ]

-- | A string default on an input whose type is a synonym of @STRING@.
synonymDefaultSrc :: Text
synonymDefaultSrc = Text.unlines
  [ "DECLARE Label IS A STRING"
  , ""
  , "DECLARE Person HAS"
  , "    base IS A NUMBER"
  , ""
  , "@export The fee"
  , "GIVEN p IS A Person, l IS A Label TYPICALLY \"x\""
  , "GIVETH A BOOLEAN"
  , "`fee` p l MEANS l EQUALS \"x\""
  ]

-- | Two exported decisions that share an input called @x@: the first writes the
-- given default, the second writes none. (Neither body reads it; an unread GIVEN
-- is still an input variable.)
defaultVsNoneSrc :: Text -> Text -> Text
defaultVsNoneSrc ty dflt = Text.unlines
  [ "DECLARE Status IS ONE OF single, married"
  , ""
  , "@export A"
  , "GIVEN x IS A " <> ty <> " " <> dflt
  , "GIVETH A NUMBER"
  , "`the a` x MEANS 1"
  , ""
  , "@export B"
  , "GIVEN x IS A " <> ty
  , "GIVETH A NUMBER"
  , "`the b` x MEANS 2"
  ]

nothingDefaultSrc :: Text
nothingDefaultSrc = Text.unlines
  [ "@export the scaled amount"
  , "GIVEN rate IS A MAYBE NUMBER TYPICALLY NOTHING"
  , "      base IS A NUMBER"
  , "GIVETH A NUMBER"
  , "scaled MEANS base"
  ]

-- | A regulative rule with its default on its own GIVEN.
bpmnGivenSrc, bpmnSectionSrc, bpmnAssumeSrc, bpmnHenceSrc, bpmnPlainSrc, bpmnFieldSrc :: Text
bpmnFieldSrc = Text.unlines
  [ "DECLARE Actor IS ONE OF Member"
  , "DECLARE Action IS ONE OF pay"
  , ""
  , "DECLARE Standing HAS"
  , "    `in good standing` IS A BOOLEAN TYPICALLY TRUE"
  , "    `years a member`   IS A NUMBER  TYPICALLY 0"
  , ""
  , "GIVEN s IS A Standing"
  , "GIVETH A DEONTIC Actor Action"
  , "`the duty` s MEANS"
  , "    PARTY Member"
  , "    MUST pay"
  , "    PROVIDED s's `in good standing`"
  , "    WITHIN 14"
  ]
bpmnGivenSrc = Text.unlines
  [ "DECLARE Actor IS ONE OF Member"
  , "DECLARE Action IS ONE OF pay"
  , ""
  , "GIVEN `is in good standing` IS A BOOLEAN TYPICALLY TRUE"
  , "GIVETH A DEONTIC Actor Action"
  , "`the duty` MEANS"
  , "    PARTY Member"
  , "    MUST pay"
  , "    PROVIDED `is in good standing`"
  , "    WITHIN 14"
  ]
bpmnSectionSrc = Text.unlines
  [ "DECLARE Actor IS ONE OF Member"
  , "DECLARE Action IS ONE OF pay"
  , ""
  , "§ `Standing`"
  , "    GIVEN `is in good standing` IS A BOOLEAN TYPICALLY TRUE"
  , ""
  , "GIVETH A DEONTIC Actor Action"
  , "`the duty` MEANS"
  , "    PARTY Member"
  , "    MUST pay"
  , "    PROVIDED `is in good standing`"
  , "    WITHIN 14"
  ]
bpmnAssumeSrc = Text.unlines
  [ "DECLARE Actor IS ONE OF Member"
  , "DECLARE Action IS ONE OF pay"
  , ""
  , "ASSUME `is in good standing` IS A BOOLEAN TYPICALLY TRUE"
  , ""
  , "GIVETH A DEONTIC Actor Action"
  , "`the duty` MEANS"
  , "    PARTY Member"
  , "    MUST pay"
  , "    PROVIDED `is in good standing`"
  , "    WITHIN 14"
  ]
bpmnHenceSrc = Text.unlines
  [ "DECLARE Actor IS ONE OF Filer"
  , "DECLARE Action IS ONE OF file, acknowledge"
  , ""
  , "GIVEN `is complete` IS A BOOLEAN TYPICALLY TRUE"
  , "GIVETH A DEONTIC Actor Action"
  , "`the acknowledgement` MEANS"
  , "    PARTY Filer"
  , "    MUST acknowledge"
  , "    PROVIDED `is complete`"
  , "    WITHIN 7"
  , ""
  , "GIVETH A DEONTIC Actor Action"
  , "`the filing` MEANS"
  , "    PARTY Filer"
  , "    MUST file"
  , "    WITHIN 30"
  , "    HENCE `the acknowledgement` TRUE"
  ]
-- | A condition that calls a helper by name and leaves its defaulted input out
-- (W4), so the source relies on the helper's own GIVEN default.
bpmnFilledSrc, bpmnFilledHelper, bpmnFilledDuty :: Text
bpmnFilledSrc = bpmnFilledHelper <> bpmnFilledDuty
bpmnFilledHelper = Text.unlines
  [ "GIVEN grace IS A NUMBER TYPICALLY 5"
  , "      days IS A NUMBER"
  , "GIVETH A BOOLEAN"
  , "`in time` grace days MEANS days LESS THAN grace"
  , ""
  ]
bpmnFilledDuty = Text.unlines
  [ "DECLARE Actor IS ONE OF Member"
  , "DECLARE Action IS ONE OF pay"
  , ""
  , "GIVETH A DEONTIC Actor Action"
  , "`the duty` MEANS"
  , "    PARTY Member"
  , "    MUST pay"
  , "    PROVIDED `in time` WITH days IS 2"
  , "    WITHIN 14"
  ]

-- | The drawn rule reaches another through HENCE, and that rule reads an ASSUME
-- that carries a default. (bpmnHenceSrc has the default on the reached rule's GIVEN.)
bpmnHenceAssumeSrc :: Text
bpmnHenceAssumeSrc = Text.unlines
  [ "DECLARE Actor IS ONE OF Filer"
  , "DECLARE Action IS ONE OF file, acknowledge"
  , ""
  , "ASSUME `is complete` IS A BOOLEAN TYPICALLY TRUE"
  , ""
  , "GIVETH A DEONTIC Actor Action"
  , "`the acknowledgement` MEANS"
  , "    PARTY Filer"
  , "    MUST acknowledge"
  , "    PROVIDED `is complete`"
  , "    WITHIN 7"
  , ""
  , "GIVETH A DEONTIC Actor Action"
  , "`the filing` MEANS"
  , "    PARTY Filer"
  , "    MUST file"
  , "    WITHIN 30"
  , "    HENCE `the acknowledgement`"
  ]

-- | The default is on a record's field that a helper reads by taking the record
-- apart, so no selector is named anywhere.
bpmnFieldPatternSrc :: Text
bpmnFieldPatternSrc = Text.unlines
  [ "DECLARE Actor IS ONE OF Member"
  , "DECLARE Action IS ONE OF pay"
  , ""
  , "DECLARE Standing HAS"
  , "    `in good standing` IS A BOOLEAN TYPICALLY TRUE"
  , "    `years a member`   IS A NUMBER"
  , ""
  , "GIVEN s IS A Standing"
  , "GIVETH A BOOLEAN"
  , "`ok` s MEANS"
  , "  CONSIDER s"
  , "  WHEN Standing g y THEN g"
  , ""
  , "GIVEN s IS A Standing"
  , "GIVETH A DEONTIC Actor Action"
  , "`the duty` s MEANS"
  , "    PARTY Member"
  , "    MUST pay"
  , "    PROVIDED `ok` s"
  , "    WITHIN 14"
  ]

-- | A rule that writes an imported @ASSUME@'s name as declared.
plainReader :: Text -> UndeclaredReader
plainReader n = MkUndeclaredReader n [] False

-- | The same ASSUME read through a helper: defined in the file the rule imports
-- (importedHelperMain, which uses importedLib's `may act`), or in the same file.
importedHelperMain, localHelperSrc :: Text
importedHelperMain = Text.unlines
  [ "IMPORT ratelib"
  , ""
  , "DECLARE Actor IS ONE OF Member"
  , "DECLARE Action IS ONE OF pay"
  , ""
  , "GIVETH A DEONTIC Actor Action"
  , "`the duty` MEANS"
  , "    PARTY Member"
  , "    MUST pay"
  , "    PROVIDED `may act`"
  , "    WITHIN 14"
  ]
localHelperSrc = Text.unlines
  [ "DECLARE Actor IS ONE OF Member"
  , "DECLARE Action IS ONE OF pay"
  , ""
  , "ASSUME `is in good standing` IS A BOOLEAN TYPICALLY TRUE"
  , ""
  , "GIVETH A BOOLEAN"
  , "`may act` MEANS `is in good standing`"
  , ""
  , "GIVETH A DEONTIC Actor Action"
  , "`the duty` MEANS"
  , "    PARTY Member"
  , "    MUST pay"
  , "    PROVIDED `may act`"
  , "    WITHIN 14"
  ]

-- | A second regulative rule that mentions no Standing.
unrelatedRuleSrc :: Text
unrelatedRuleSrc = Text.unlines
  [ ""
  , "GIVETH A DEONTIC Actor Action"
  , "`the unrelated duty` MEANS"
  , "    PARTY Member"
  , "    MUST pay"
  , "    WITHIN 30"
  ]

bpmnPlainSrc = Text.unlines
  [ "DECLARE Actor IS ONE OF Member"
  , "DECLARE Action IS ONE OF pay"
  , ""
  , "GIVEN `is in good standing` IS A BOOLEAN"
  , "GIVETH A DEONTIC Actor Action"
  , "`the duty` MEANS"
  , "    PARTY Member"
  , "    MUST pay"
  , "    PROVIDED `is in good standing`"
  , "    WITHIN 14"
  ]

yscriptAssumeSrc, yscriptSectionSrc, yscriptControlSrc, yscriptUnreadSrc :: Text
yscriptAssumeSrc = Text.unlines
  [ "ASSUME `has capacity` IS A BOOLEAN TYPICALLY TRUE"
  , "ASSUME `is adult` IS A BOOLEAN"
  , ""
  , "@export May contract"
  , "`may contract` MEANS `has capacity` AND `is adult`"
  ]
yscriptSectionSrc = Text.unlines
  [ "§ `Capacity`"
  , "    GIVEN `has capacity` IS A BOOLEAN TYPICALLY TRUE"
  , "          `is adult` IS A BOOLEAN"
  , ""
  , "@export May contract"
  , "`may contract` MEANS `has capacity` AND `is adult`"
  ]
yscriptControlSrc = Text.unlines
  [ "ASSUME `has capacity` IS A BOOLEAN"
  , "ASSUME `is adult` IS A BOOLEAN"
  , ""
  , "@export May contract"
  , "`may contract` MEANS `has capacity` AND `is adult`"
  ]
yscriptUnreadSrc = Text.unlines
  [ "ASSUME `has capacity` IS A BOOLEAN"
  , "ASSUME `is adult` IS A BOOLEAN"
  , "ASSUME `an unrelated fact` IS A BOOLEAN TYPICALLY TRUE"
  , ""
  , "@export May contract"
  , "`may contract` MEANS `has capacity` AND `is adult`"
  ]

-- | A library whose defaults a rule in another file reads (W9 review F1: a
-- default read through an @IMPORT@ was dropped without a note). A record field
-- and an @ASSUME@ the main module reads, one it does not, and a rule whose own
-- @GIVEN@ carries a default.
importedLib :: Text
importedLib = Text.unlines
  [ "DECLARE Config HAS"
  , "    timeout IS A NUMBER TYPICALLY 30"
  , "    retries IS A NUMBER"
  , "    grace   IS A NUMBER TYPICALLY 5"
  , ""
  , "ASSUME allowance IS A NUMBER TYPICALLY 100"
  , ""
  , "ASSUME `an unrelated fact` IS A NUMBER TYPICALLY 7"
  , ""
  , "ASSUME `is in good standing` IS A BOOLEAN TYPICALLY TRUE"
  , ""
  , "GIVEN k IS A NUMBER TYPICALLY 9"
  , "GIVETH A NUMBER"
  , "`library rule` k MEANS k"
  , ""
  , "GIVETH A BOOLEAN"
  , "`may act` MEANS `is in good standing`"
  ]

-- | Imported @ASSUME@s of each shape: one read through a local helper, one that
-- takes arguments, one with an @AKA@, one nothing reads, an @ASSUME@d type, a
-- rule of the library that reads one, a section @GIVEN@, and one read by its
-- full name.
assumeLib, assumeMain, assumeUnnamedMain, assumeShadowedMain, assumeFieldMain, assumeViaRuleMain, assumeViaSectionMain, assumeLocalSrc :: Text
-- `the first` reads the library's `threshold` only in a WHERE binding nothing
-- uses; `the second` writes a GIVEN of its own with that name into L4 text.
assumeShadowedMain = Text.unlines
  [ "IMPORT assumelib"
  , ""
  , "@export First"
  , "GIVEN x IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`first` x MEANS x PLUS 1"
  , "    WHERE"
  , "        `unused` MEANS threshold"
  , ""
  , "@export Second"
  , "GIVEN p IS A BOOLEAN"
  , "      q IS A BOOLEAN"
  , "      threshold IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`second` p q threshold MEANS (IF p AT LEAST q THEN 1 ELSE 0) PLUS threshold"
  ]
assumeFieldMain = Text.unlines
  [ "IMPORT assumelib"
  , ""
  , "DECLARE Box HAS"
  , "    n IS A NUMBER"
  , "    total IS A NUMBER MEANS n PLUS threshold"
  , ""
  , "@export The sum"
  , "GIVEN b IS A Box"
  , "GIVETH A NUMBER"
  , "`the sum` b MEANS b's total PLUS `the other name` PLUS Facts.level"
  ]
assumeUnnamedMain = Text.unlines
  [ "IMPORT assumelib"
  , ""
  , "DECLARE Box HAS"
  , "    n IS A NUMBER"
  , "    total IS A NUMBER MEANS n PLUS threshold"
  , ""
  , "GIVEN x IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`plain` x MEANS x PLUS 1"
  , "    WHERE"
  , "        `unused` MEANS threshold"
  ]
assumeLib = Text.unlines
  [ "ASSUME Widget IS A TYPE"
  , "ASSUME threshold IS A NUMBER"
  , "ASSUME unread IS A NUMBER"
  , "ASSUME `rate of` IS A FUNCTION FROM NUMBER TO NUMBER"
  , "ASSUME `a rate` AKA `the other name` IS A NUMBER"
  , ""
  , "GIVETH A NUMBER"
  , "`reads it` MEANS threshold"
  , ""
  , "§ `Params`"
  , "    GIVEN `a section rate` IS A NUMBER TYPICALLY 2"
  , ""
  , "GIVETH A NUMBER"
  , "`section reader` MEANS `a section rate`"
  , ""
  , "§ `Facts`"
  , "ASSUME level IS A NUMBER"
  ]
assumeMain = Text.unlines
  [ "IMPORT assumelib"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`helper` n MEANS n PLUS threshold"
  , ""
  , "@export The sum"
  , "GIVEN n IS A NUMBER"
  , "      w IS A Widget"
  , "GIVETH A NUMBER"
  , "`the sum` n w MEANS `helper` n PLUS `rate of` n"
  ]
assumeViaRuleMain = Text.unlines
  [ "IMPORT assumelib"
  , ""
  , "@export The sum"
  , "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`the sum` n MEANS n PLUS `reads it`"
  ]
assumeViaSectionMain = Text.unlines
  -- not @export: the checker refuses an export that reaches an imported section input
  [ "IMPORT assumelib"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`the sum` n MEANS n PLUS `a section rate`"
  ]
assumeLocalSrc = Text.unlines
  [ "ASSUME threshold IS A NUMBER"
  , ""
  , "@export The sum"
  , "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`the sum` n MEANS n PLUS threshold"
  ]

importedDmnMain, importedBpmnMain, importedBpmnFieldMain :: Text
importedBpmnFieldMain = Text.unlines
  [ "IMPORT ratelib"
  , ""
  , "DECLARE Actor IS ONE OF Member"
  , "DECLARE Action IS ONE OF pay"
  , ""
  , "GIVEN c IS A Config"
  , "GIVETH A DEONTIC Actor Action"
  , "`the duty` c MEANS"
  , "    PARTY Member"
  , "    MUST pay"
  , "    PROVIDED c's timeout AT LEAST 10"
  , "    WITHIN 14"
  ]
importedDmnMain = Text.unlines
  [ "IMPORT ratelib"
  , ""
  , "@export The budget"
  , "GIVEN c IS A Config"
  , "GIVETH A NUMBER"
  , "`the budget` c MEANS (c's timeout) TIMES (c's retries) PLUS allowance"
  ]
importedBpmnMain = Text.unlines
  [ "IMPORT ratelib"
  , ""
  , "DECLARE Actor IS ONE OF Member"
  , "DECLARE Action IS ONE OF pay"
  , ""
  , "GIVETH A DEONTIC Actor Action"
  , "`the duty` MEANS"
  , "    PARTY Member"
  , "    MUST pay"
  , "    PROVIDED `is in good standing`"
  , "    WITHIN 14"
  ]

-- ---------------------------------------------------------------------------
-- Per-backend helpers
-- ---------------------------------------------------------------------------

dmnDrg :: Module Resolved -> TypeCheckWithDepsResult -> Drg
dmnDrg m tc =
  lowerModule
    defaultDmnLowerOptions
      { dloModelName        = "probe"
      , dloSubstitution     = tc.tcdSubstitution
      , dloFlavor           = FlavorCamunda
      , dloMaybePredicates  =
          resolveMaybePredicates embeddedLibraryModule m tc.tcdEnvironment tc.tcdEntityInfo
      , dloExternalRefNames = Just Set.empty
      , dloImportedModules  = importedModulesOf tc
      }
    m

dmnTypicallyNotes :: Drg -> [FidelityNote]
dmnTypicallyNotes drg = [ n | n <- (dmnReport drg).notes, n.code == "D-TYPICALLY" ]

relational :: Text -> Either [Text] RelProgram
relational src =
  let tc = checked src
  in either (Left . map renderLowerError) Right
       (Relational.lowerModule Relational.defaultLowerOptions tc.tcdEntityInfo tc.tcdModule)

-- | The same, over a module whose defaults have been rewritten into expressions.
relationalComputed :: Text -> Either [Text] RelProgram
relationalComputed src =
  let tc = checked src
  in either (Left . map renderLowerError) Right
       (Relational.lowerModule Relational.defaultLowerOptions tc.tcdEntityInfo
          (withComputedDefaults tc.tcdModule))

relationalTypically :: RelProgram -> [FidelityNote]
relationalTypically p = [ n | n <- p.rpgFidelity.notes, n.code == "R-TYPICALLY" ]

openFiscaOut :: TypeCheckWithDepsResult -> Module Resolved -> Either [Text] Text
openFiscaOut tc m = case OpenFisca.lowerModule tc.tcdEntityInfo m of
  Left es   -> Left (map OpenFisca.renderLowerError es)
  Right pkg -> Right (OpenFisca.renderPackage pkg)

catalaOut :: Module Resolved -> Either [Text] Text
catalaOut m = case Catala.lowerModule m of
  Left es   -> Left (map Catala.renderLowerError es)
  Right cm  -> Right (CatalaEmit.renderModule cm)

-- | A rule's own @GIVEN@ read as a plain scalar decision, with and without the default.
withoutDefault :: Text -> Text
withoutDefault = Text.replace " TYPICALLY 3" ""

yscriptErrors :: Module Resolved -> [Text]
yscriptErrors m = case Yscript.lowerModule m of
  Left es -> map Yscript.renderLowerError es
  Right _ -> []

-- | The OpenFisca export of a source as written.
openFiscaOf :: Text -> Either [Text] Text
openFiscaOf src = let tc = checked src in openFiscaOut tc tc.tcdModule

-- | The same, over its module rewritten after checking.
openFiscaRewritten :: (Module Resolved -> Module Resolved) -> Text -> Either [Text] Text
openFiscaRewritten f src = let tc = checked src in openFiscaOut tc (f tc.tcdModule)

bpmnNotes :: Module Resolved -> Text -> [FidelityNote]
bpmnNotes = bpmnNotesWith []

-- | The same, for a module that imports others: the imports' modules go in as
-- the CLI passes them.
bpmnNotesWith :: [Module Resolved] -> Module Resolved -> Text -> [FidelityNote]
bpmnNotesWith imports m rule =
  concat [ bpmnDefaultNotes imports m g | g <- extractStateGraphs m, g.sgName == rule ]

-- | Does some message in the list contain this text?
mentions :: Text -> [Text] -> Bool
mentions needle = any (Text.isInfixOf needle)

spec :: Spec
spec = do
  ------------------------------------------------------------------------
  describe "where a TYPICALLY is written (L4.Interchange.Typically)" $ do
    let sites = sitesOf (moduleOf fourPlaces)
        kindOf n = [ s.kind | s <- sites, s.name == n ]

    it "finds a record field, a section GIVEN, an ASSUME and a rule GIVEN, in source order" $
      map (\s -> (s.name, s.kind)) sites `shouldBe`
        [ ("timeout", DefaultOnRecordField)
        , ("rate", DefaultOnSectionGiven)
        , ("allowance", DefaultOnAssume)
        , ("factor", DefaultOnRuleGiven)
        ]

    it "tells a section GIVEN from the written ASSUME, though the checker makes both ASSUMEs" $ do
      kindOf "rate" `shouldBe` [DefaultOnSectionGiven]
      kindOf "allowance" `shouldBe` [DefaultOnAssume]

    it "names the owner of a field and of a rule's GIVEN, and no owner for the others" $
      map (\s -> (s.name, s.owner)) sites `shouldBe`
        [ ("timeout", Just "Config"), ("rate", Nothing)
        , ("allowance", Nothing), ("factor", Just "budget") ]

    it "classifies and spells each literal the way source would" $ do
      map (describeDefault . classifyDefault . (.value)) sites `shouldBe` ["30", "3", "100", "2"]
      all (isLiteralDefault . classifyDefault . (.value)) sites `shouldBe` True

    it "finds nothing in a module that writes no TYPICALLY" $
      sitesOf (moduleOf yscriptControlSrc) `shouldBe` []

    it "classifies an expression as computed, and prints it" $ do
      let sitesC = sitesOf (withComputedDefaults (moduleOf fourPlaces))
      map (isLiteralDefault . classifyDefault . (.value)) sitesC `shouldBe` [False, False, False, False]
      map (describeDefault . classifyDefault . (.value)) sitesC `shouldBe`
        ["30 PLUS 1", "3 PLUS 1", "100 PLUS 1", "2 PLUS 1"]

  ------------------------------------------------------------------------
  describe "OpenFisca: maps every default, and refuses what it cannot map" $ do
    let out = succeeds (openFiscaOf openFiscaSrc)

    it "writes a number, a boolean and a string as default_value, on fields and on GIVENs" $ do
      out `shouldSatisfy` Text.isInfixOf "    default_value = 40.0\n"
      out `shouldSatisfy` Text.isInfixOf "    default_value = True\n"
      out `shouldSatisfy` Text.isInfixOf "    default_value = 3.0\n"
      out `shouldSatisfy` Text.isInfixOf "    default_value = 'standard'\n"

    it "writes an enum default as the member the source wrote, not the first declared" $ do
      out `shouldSatisfy` Text.isInfixOf "default_value = Status.married"
      out `shouldSatisfy` (not . Text.isInfixOf "default_value = Status.single")

    it "defines an input variable for a defaulted field (it used to vanish)" $ do
      out `shouldSatisfy` Text.isInfixOf "class hours_a_week(Variable):"
      out `shouldSatisfy` Text.isInfixOf "class is_resident(Variable):"

    it "writes no default_value for an input that has none" $
      succeeds (openFiscaOf (withoutDefault ruleGivenSrc))
        `shouldSatisfy` (not . Text.isInfixOf "default_value")

    it "refuses a MAYBE input for its type, so a NOTHING default is never written as a value" $
      refuses (openFiscaOf nothingDefaultSrc)
        `shouldSatisfy` mentions "has type MAYBE OF NUMBER"

    it "accepts TYPICALLY EMPTY on a LIST OF field: a role nobody fills is already empty" $
      succeeds (openFiscaOf listFieldSrc)
        `shouldBe` succeeds (openFiscaOf (Text.replace " TYPICALLY EMPTY" "" listFieldSrc))

    it "refuses any other default on a LIST OF field, rather than dropping it" $
      refuses (openFiscaRewritten
                 (withDefaultsAs (const (Lit emptyAnno (NumericLit emptyAnno 1)))) listFieldSrc)
        `shouldSatisfy` mentions "`members` is a LIST OF records and carries TYPICALLY 1"

    it "writes a default on a GIVEN of a synonym type, as the synonym expands" $
      succeeds (openFiscaOf synonymDefaultSrc) `shouldSatisfy` Text.isInfixOf "default_value = 'x'"

    it "treats a default equal to OpenFisca's own as no disagreement: 0, FALSE and the first member against none" $ do
      succeeds (openFiscaOf (defaultVsNoneSrc "NUMBER" "TYPICALLY 0")) `shouldSatisfy` Text.isInfixOf "class x(Variable):"
      succeeds (openFiscaOf (defaultVsNoneSrc "BOOLEAN" "TYPICALLY FALSE")) `shouldSatisfy` Text.isInfixOf "class x(Variable):"
      succeeds (openFiscaOf (defaultVsNoneSrc "Status" "TYPICALLY single")) `shouldSatisfy` Text.isInfixOf "class x(Variable):"

    it "refuses a default that differs from OpenFisca's own against none, and says what none means" $ do
      let msgs src = refuses (openFiscaOf src)
      msgs (defaultVsNoneSrc "NUMBER" "TYPICALLY 3") `shouldSatisfy` mentions "different TYPICALLY defaults (3 and none"
      msgs (defaultVsNoneSrc "BOOLEAN" "TYPICALLY TRUE") `shouldSatisfy` mentions "(TRUE and none"
      -- an enum's undefaulted side is its first member, whether or not it was written
      msgs (defaultVsNoneSrc "Status" "TYPICALLY married")
        `shouldSatisfy` mentions "(Status.married and Status.single (the first member, which is also what no TYPICALLY gives)"
      msgs (defaultVsNoneSrc "NUMBER" "TYPICALLY 3")
        `shouldSatisfy` mentions "OpenFisca then gives the input its own default for its type"

    it "refuses two exported decisions that disagree about an input's default, and names both" $
      refuses (openFiscaOf conflictSrc)
        `shouldSatisfy` mentions "different TYPICALLY defaults (3 and 5)"

    it "refuses an expression default rather than dropping it" $
      refuses (openFiscaRewritten withComputedDefaults ruleGivenSrc)
        `shouldSatisfy` mentions "TYPICALLY 3 PLUS 1 has no OpenFisca value"

  ------------------------------------------------------------------------
  describe "Blawx (relational middle end): says what it dropped" $ do
    let prg   = succeeds (relational fourPlaces)
        notes = relationalTypically prg

    it "reports every place the lowering reached: a field, a section input, an ASSUME and a rule GIVEN" $
      map (.element) notes `shouldMatchList` ["timeout", "rate", "allowance", "factor"]

    it "words each kind for what it is" $ do
      let msgOf e = [ n.message | n <- notes, n.element == e ]
      msgOf "timeout"   `shouldSatisfy` mentions "the field `timeout` of `Config` carries TYPICALLY 30"
      msgOf "rate"      `shouldSatisfy` mentions "the section GIVEN `rate` carries TYPICALLY 3"
      msgOf "allowance" `shouldSatisfy` mentions "the ASSUME `allowance` carries TYPICALLY 100"
      msgOf "factor"    `shouldSatisfy` mentions "the GIVEN `factor` of `budget` carries TYPICALLY 2"

    it "is lossy under one code" $ do
      map (.code) notes `shouldBe` replicate 4 "R-TYPICALLY"

    it "does not report a TYPICALLY on a decision nothing lowered" $ do
      let unreached = Text.unlines
            [ "@export the scaled amount"
            , "GIVEN base IS A NUMBER"
            , "GIVETH A NUMBER"
            , "scaled MEANS base"
            , ""
            , "GIVEN rate IS A NUMBER TYPICALLY 3"
            , "GIVETH A NUMBER"
            , "unused rate MEANS rate"
            ]
      relationalTypically (succeeds (relational unreached)) `shouldBe` []

    it "reports an expression default too, by printing it" $
      map (.message) (relationalTypically (succeeds (relationalComputed ruleGivenSrc)))
        `shouldSatisfy` mentions "carries TYPICALLY 3 PLUS 1"

    it "carries the notes into the header of the .pl dump, one % line each, and only then" $
      let blawxPrg   = succeeds (relational blawxSrc)
          blawxNotes = relationalTypically blawxPrg
      in case lowerBlawx blawxPrg of
        Left es -> expectationFailure (show (map renderLowerError es))
        Right doc -> do
          let withNotes    = renderPlDumpWith blawxNotes "probe.l4" doc
              withoutNotes = renderPlDumpWith [] "probe.l4" doc
              header t = takeWhile (/= "") (Text.lines t)
          length blawxNotes `shouldBe` 2
          length (header withNotes) `shouldBe` length (header withoutNotes) + 2
          all (Text.isPrefixOf "% ") (header withNotes) `shouldBe` True
          length (filter (Text.isInfixOf "R-TYPICALLY") (header withNotes)) `shouldBe` 2
          -- with no notes the header is the two lines it always was
          length (header withoutNotes) `shouldBe` 2

  ------------------------------------------------------------------------
  describe "DMN and dmn-md: no default exists in the target, so each is reported" $ do
    let m   = moduleOf fourPlaces
        tc  = checked fourPlaces
        drg = dmnDrg m tc

    it "reports a D-TYPICALLY for a field, a section GIVEN, an ASSUME and a rule GIVEN" $
      map (.element) (dmnTypicallyNotes drg) `shouldMatchList`
        ["Config.timeout", "input_rate", "input_allowance", "input_factor"]

    it "is Lossy and names what each engine does with an omitted input" $ do
      let ns = dmnTypicallyNotes drg
      map (.code) ns `shouldBe` replicate 4 "D-TYPICALLY"
      map (.severity) ns `shouldBe` replicate 4 Lossy
      -- a top-level input: Camunda reads null, KIE refuses the decision
      let inputs = [ n | n <- ns, n.element /= "Config.timeout" ]
      length inputs `shouldBe` 3
      all (Text.isInfixOf "`null` on Camunda 8, a model error on KIE" . (.message)) inputs `shouldBe` True

    it "says of a record field what was measured of one: both engines read null, and neither complains" $ do
      -- A missing itemComponent is NOT a missing input on KIE. It is answered
      -- (as null) and reported SUCCEEDED, so the note must not send a reader
      -- to KIE for a loud failure it will not give.
      -- (jl4/examples/dmn/defaults-omit-component.cases.json)
      let field = [ n | n <- dmnTypicallyNotes drg, n.element == "Config.timeout" ]
      map (.message) field `shouldSatisfy` all (Text.isInfixOf "`null` for it on Camunda 8 and on KIE alike, and neither reports an error")
      map (.message) field `shouldSatisfy` all (not . Text.isInfixOf "a model error on KIE")
      -- worded for a consumer that builds the record, which is true whether or not a decision reads it
      map (.message) field `shouldSatisfy` all (Text.isInfixOf "an evaluation that builds a `Config` without `timeout`")

    it "carries the same four notes into the dmnmd report" $
      length [ () | n <- (markdownReport drg).notes, n.code == "D-TYPICALLY" ] `shouldBe` 4

    it "reports an expression default as well, printing it rather than missing it" $ do
      let drgC = dmnDrg (withComputedDefaults m) tc
      length (dmnTypicallyNotes drgC) `shouldBe` 4
      map (.message) (dmnTypicallyNotes drgC) `shouldSatisfy` mentions "carries TYPICALLY 30 PLUS 1"

    it "says nothing about TYPICALLY when the module writes none" $ do
      let src = withoutDefault ruleGivenSrc
      dmnTypicallyNotes (dmnDrg (moduleOf src) (checked src)) `shouldBe` []

    it "reports a field default it reads through an IMPORT, names the module, and leaves an unread one alone" $ do
      let tcI = checkedIn [("ratelib", importedLib)] importedDmnMain
          ns  = dmnTypicallyNotes (dmnDrg tcI.tcdModule tcI)
      -- the imported ASSUME `allowance` is refused, not noted (below)
      map (.element) ns `shouldBe` ["Config.timeout"]
      map (.message) ns `shouldSatisfy` all (Text.isInfixOf "(in the imported module `ratelib`)")
      map (.message) ns `shouldSatisfy` all (Text.isInfixOf "DMN has no default for an itemComponent")
      -- a rule's own GIVEN default in the library is not this model's loss
      map (.message) ns `shouldSatisfy` (not . mentions "library rule")
      -- nor a defaulted field of the imported record that no decision reads
      map (.message) ns `shouldSatisfy` (not . mentions "`grace`")
      -- the dmnmd report carries it too
      length [ () | n <- (markdownReport (dmnDrg tcI.tcdModule tcI)).notes, n.code == "D-TYPICALLY" ] `shouldBe` 1

    -- bench card N550 (accept, option A, 2026-12-04): "DMN refuses an imported
    -- `ASSUME` it cannot declare". The lowering names them; the CLI refuses.
    it "records an imported ASSUME a decision names, which the model cannot declare, with its module" $ do
      let tcI = checkedIn [("ratelib", importedLib)] importedDmnMain
      (dmnDrg tcI.tcdModule tcI).drgUndeclaredImports `shouldBe`
        [ MkUndeclaredImport "allowance" "ratelib" [plainReader "the budget"] False ]

    it "records one with no TYPICALLY, through a local helper and with arguments, and nothing it need not" $ do
      let tcI = checkedIn [("assumelib", assumeLib)] assumeMain
      (dmnDrg tcI.tcdModule tcI).drgUndeclaredImports `shouldBe`
        [ MkUndeclaredImport "threshold" "assumelib" [plainReader "helper"] False
        , MkUndeclaredImport "rate of" "assumelib" [plainReader "the sum"] True
        ]

    it "records nothing when the model never names the ASSUME: an unused WHERE binding, an unused computed field" $ do
      let tcI = checkedIn [("assumelib", assumeLib)] assumeUnnamedMain
      (dmnDrg tcI.tcdModule tcI).drgUndeclaredImports `shouldBe` []

    it "records nothing when only another definition's L4 text spells a name of its own like the ASSUME" $ do
      let tcI  = checkedIn [("assumelib", assumeLib)] assumeShadowedMain
          drgS = dmnDrg tcI.tcdModule tcI
      -- the shape that matters: `second` is in the model as L4 text, whose body
      -- names its own `threshold`, and `first` is FEEL that names nothing
      [ n.message | n <- (dmnReport drgS).notes, n.element == "decision_second" ]
        `shouldSatisfy` mentions "the emitted text is raw L4"
      drgS.drgUndeclaredImports `shouldBe` []

    it "records a computed field that names the ASSUME, and how each reader writes the name" $ do
      let tcI = checkedIn [("assumelib", assumeLib)] assumeFieldMain
      (dmnDrg tcI.tcdModule tcI).drgUndeclaredImports `shouldBe`
        [ MkUndeclaredImport "threshold" "assumelib"
            [ MkUndeclaredReader "total" [] True ] False
        , MkUndeclaredImport "a rate" "assumelib"
            [ MkUndeclaredReader "the sum" ["the other name"] False ] False
        , MkUndeclaredImport "level" "assumelib"
            [ MkUndeclaredReader "the sum" ["Facts.level"] False ] False
        ]

    it "records nothing for a function or section GIVEN of the library, or an ASSUME of the exported file" $ do
      let viaRule    = checkedIn [("assumelib", assumeLib)] assumeViaRuleMain
          viaSection = checkedIn [("assumelib", assumeLib)] assumeViaSectionMain
          local      = checked assumeLocalSrc
      (dmnDrg viaRule.tcdModule viaRule).drgUndeclaredImports `shouldBe` []
      (dmnDrg viaSection.tcdModule viaSection).drgUndeclaredImports `shouldBe` []
      (dmnDrg local.tcdModule local).drgUndeclaredImports `shouldBe` []

    it "would have said nothing of an imported default before it was handed the imports (the control)" $ do
      let tcI  = checkedIn [("ratelib", importedLib)] importedDmnMain
          bare = dmnDrg tcI.tcdModule (tcI { tcdResolvedImports = [] })
      dmnTypicallyNotes bare `shouldBe` []

  ------------------------------------------------------------------------
  describe "BPMN: a process cannot carry a default, so each is reported" $ do
    it "reports a default on the drawn rule's own GIVEN" $
      map (.code) (bpmnNotes (moduleOf bpmnGivenSrc) "the duty") `shouldBe` ["P-TYPICALLY"]

    it "reports a default on a section GIVEN the rule reads" $
      map (.code) (bpmnNotes (moduleOf bpmnSectionSrc) "the duty") `shouldBe` ["P-TYPICALLY"]

    it "reports a default on an ASSUME the rule reads" $
      map (.code) (bpmnNotes (moduleOf bpmnAssumeSrc) "the duty") `shouldBe` ["P-TYPICALLY"]

    -- The call a HENCE makes supplies every argument, so the source never relies
    -- on the callee's default in this process, and the old note ("the source says
    -- an unsupplied `is complete` is TRUE") described a presumption that was not
    -- in play. What the process loses is the argument, which BPMN has never drawn.
    it "says nothing of a default on the GIVEN of a rule the drawn rule reaches through HENCE" $
      bpmnNotes (moduleOf bpmnHenceSrc) "the filing" `shouldBe` []

    it "says nothing of it when the HENCE passes the opposite of the default, either" $
      bpmnNotes (moduleOf (Text.replace "HENCE `the acknowledgement` TRUE" "HENCE `the acknowledgement` FALSE" bpmnHenceSrc))
        "the filing" `shouldBe` []

    it "still reports a default on the drawn rule's own GIVEN when it is the rule reached (the control)" $
      -- drawing `the acknowledgement` itself: its GIVEN is a process input, nothing supplies it
      map (.code) (bpmnNotes (moduleOf bpmnHenceSrc) "the acknowledgement") `shouldBe` ["P-TYPICALLY"]

    it "reports a default on an ASSUME that a rule reached through HENCE reads" $ do
      let ns = bpmnNotes (moduleOf bpmnHenceAssumeSrc) "the filing"
      map (.code) ns `shouldBe` ["P-TYPICALLY"]
      map (.message) ns `shouldSatisfy` mentions "the ASSUME `is complete` carries TYPICALLY TRUE"

    -- A condition is opaque text in the BPMN, and a helper may read a field by
    -- naming it (`s's field`) or by taking the record apart (`CONSIDER s WHEN
    -- Standing g y THEN g`), which names no selector. The process has lost the
    -- default of every field of a record it handles either way.
    it "reports every defaulted field of a record the rule handles, the one a condition names and the one it does not" $ do
      let ns = bpmnNotes (moduleOf bpmnFieldSrc) "the duty"
      map (.code) ns `shouldBe` ["P-TYPICALLY", "P-TYPICALLY"]
      map (.element) ns `shouldBe` ["in good standing", "years a member"]
      map (.message) ns `shouldSatisfy`
        mentions "the field `in good standing` of `Standing` carries TYPICALLY TRUE"
      map (.message) ns `shouldSatisfy` mentions "an instance that holds a `Standing` without it does not get TRUE"
      map (.message) ns `shouldSatisfy` mentions "the field `years a member` of `Standing` carries TYPICALLY 0"

    it "reports a field a helper reads by taking the record apart, though no selector is named" $ do
      let ns = bpmnNotes (moduleOf bpmnFieldPatternSrc) "the duty"
      map (.element) ns `shouldBe` ["in good standing"]

    it "says nothing of a record's fields when the rule handles no such record (the control)" $
      -- the same module drawn from a rule that never mentions Standing
      bpmnNotes (moduleOf (bpmnFieldPatternSrc <> unrelatedRuleSrc)) "the unrelated duty" `shouldBe` []

    it "reports nothing when the module writes no TYPICALLY" $
      bpmnNotes (moduleOf bpmnPlainSrc) "the duty" `shouldBe` []

    -- Since W4 a named application may leave a defaulted input to its default,
    -- and BPMN prints the call as written, without it.
    it "reports a reached rule's GIVEN default when a call leaves the input to it, and not when it supplies it" $ do
      let omitted = bpmnNotes (moduleOf bpmnFilledSrc) "the duty"
      map (.element) omitted `shouldBe` ["grace"]
      map (.message) omitted `shouldSatisfy`
        mentions "a call this process reaches leaves `grace` to that default"
      bpmnNotes (moduleOf (Text.replace "WITH days IS 2" "WITH grace IS 5, days IS 2" bpmnFilledSrc)) "the duty"
        `shouldBe` []

    it "reports it for a helper in an IMPORTED file too, and names the module" $ do
      let tcI = checkedIn [("timelib", bpmnFilledHelper)] ("IMPORT timelib\n\n" <> bpmnFilledDuty)
          ns  = bpmnNotesWith (importsOf tcI) tcI.tcdModule "the duty"
      map (.element) ns `shouldBe` ["grace"]
      map (.message) ns `shouldSatisfy`
        mentions "the GIVEN `grace` of `in time` (in the imported module `timelib`) carries TYPICALLY 5"

    it "reports a default on an ASSUME the rule reads through an IMPORT, and names the module" $ do
      let tcI = checkedIn [("ratelib", importedLib)] importedBpmnMain
          ns  = bpmnNotesWith (importsOf tcI) tcI.tcdModule "the duty"
      map (.code) ns `shouldBe` ["P-TYPICALLY"]
      map (.message) ns `shouldSatisfy`
        mentions "the ASSUME `is in good standing` (in the imported module `ratelib`) carries TYPICALLY TRUE"

    it "reports the defaulted fields of an IMPORTED record the rule handles, and nothing else the library writes" $ do
      let tcI = checkedIn [("ratelib", importedLib)] importedBpmnFieldMain
          ns  = bpmnNotesWith (importsOf tcI) tcI.tcdModule "the duty"
      map (.element) ns `shouldBe` ["timeout", "grace"]
      map (.message) ns `shouldSatisfy`
        mentions "the field `timeout` of `Config` (in the imported module `ratelib`) carries TYPICALLY 30"
      -- not the ASSUMEs nobody reads, nor the library rule's own GIVEN
      map (.message) ns `shouldSatisfy` (not . mentions "an unrelated fact")
      map (.message) ns `shouldSatisfy` (not . mentions "library rule")

    -- The same helper, `may act`, reads the same ASSUME. Defined in the rule's own
    -- file the note appeared; defined in an imported file the call graph stopped at
    -- the import and nothing did. Both emit the identical conditionExpression.
    it "reports an ASSUME read through a helper defined in an IMPORTED file, as it does for a local helper" $ do
      let tcI = checkedIn [("ratelib", importedLib)] importedHelperMain
          viaImport = bpmnNotesWith (importsOf tcI) tcI.tcdModule "the duty"
          viaLocal  = bpmnNotes (moduleOf localHelperSrc) "the duty"
      map (.code) viaLocal `shouldBe` ["P-TYPICALLY"]
      map (.code) viaImport `shouldBe` ["P-TYPICALLY"]
      map (.message) viaImport `shouldSatisfy`
        mentions "the ASSUME `is in good standing` (in the imported module `ratelib`) carries TYPICALLY TRUE"

    it "says nothing of it when the helper's file is not handed over (the control)" $ do
      let tcI = checkedIn [("ratelib", importedLib)] importedHelperMain
      bpmnNotes tcI.tcdModule "the duty" `shouldBe` []

    it "says nothing of that default when it is not handed the imports (the control)" $ do
      let tcI = checkedIn [("ratelib", importedLib)] importedBpmnMain
      bpmnNotes tcI.tcdModule "the duty" `shouldBe` []

    it "prints an expression default too, instead of missing it" $
      map (.message) (bpmnNotes (withComputedDefaults (moduleOf bpmnGivenSrc)) "the duty")
        `shouldSatisfy` mentions "carries TYPICALLY IF TRUE THEN TRUE ELSE TRUE"

  ------------------------------------------------------------------------
  describe "yscript: refuses an input with a default, as R5 requires" $ do
    it "refuses an ASSUME the exported rule reads, naming it and its default" $
      yscriptErrors (moduleOf yscriptAssumeSrc) `shouldSatisfy`
        mentions "`has capacity`: carries TYPICALLY TRUE"

    it "refuses a section GIVEN the same way" $
      yscriptErrors (moduleOf yscriptSectionSrc) `shouldSatisfy`
        mentions "`has capacity`: carries TYPICALLY TRUE"

    it "refuses an expression default as well" $
      yscriptErrors (withComputedDefaults (moduleOf yscriptAssumeSrc)) `shouldSatisfy`
        mentions "carries TYPICALLY IF TRUE THEN TRUE ELSE TRUE"

    it "compiles the same module once the TYPICALLY is gone (the control)" $
      Yscript.lowerModule (moduleOf yscriptControlSrc) `shouldSatisfy` isRight

    it "does not refuse a default on a fact the exported rule never reads" $
      Yscript.lowerModule (moduleOf yscriptUnreadSrc) `shouldSatisfy` isRight

    it "refuses the whole module, not just the offender (all-or-nothing)" $
      Yscript.lowerModule (moduleOf yscriptAssumeSrc) `shouldSatisfy` isLeft

  ------------------------------------------------------------------------
  describe "Catala: maps a GIVEN's default to a context, and says what it cannot" $ do
    let out = succeeds (catalaOut (moduleOf fourPlaces))

    it "lowers a section GIVEN's TYPICALLY to a context with an in-scope default" $ do
      out `shouldSatisfy` Text.isInfixOf "  context rate content decimal"
      out `shouldSatisfy` Text.isInfixOf "definition rate\n    equals\n      3.0"

    -- bench card N550 (accept, option A, 2026-12-04): an ASSUME's default is
    -- only noted, and its variable is the plain input it was before
    it "only notes an ASSUME's TYPICALLY: a plain input, no in-scope default, and a note that it was dropped" $ do
      out `shouldSatisfy` Text.isInfixOf "  input allowance content decimal"
      out `shouldSatisfy` (not . Text.isInfixOf "context allowance")
      out `shouldSatisfy` (not . Text.isInfixOf "definition allowance")
      out `shouldSatisfy` Text.isInfixOf "the ASSUME `allowance` carries TYPICALLY 100, which is dropped"

    it "still lowers a rule GIVEN's TYPICALLY (R10), unchanged" $ do
      out `shouldSatisfy` Text.isInfixOf "  context factor content decimal"
      out `shouldSatisfy` Text.isInfixOf "definition factor\n    equals\n      2.0"

    it "says in the notes that a record field's default was dropped, and still emits the field" $ do
      out `shouldSatisfy` Text.isInfixOf "field `timeout` of `Config` carries TYPICALLY 30, which is dropped"
      out `shouldSatisfy` Text.isInfixOf "  data timeout content decimal"

    it "lowers an expression default as the in-scope definition, so a new kind of default is not lost" $ do
      let rewritten = succeeds (catalaOut (withComputedDefaults (moduleOf fourPlaces)))
      rewritten `shouldSatisfy` Text.isInfixOf "definition rate\n    equals\n      (3.0 + 1.0)"
      -- and the ASSUME's, which is noted and not applied, is not lost either
      rewritten `shouldSatisfy` Text.isInfixOf "the ASSUME `allowance` carries TYPICALLY"

    it "writes no context for an input with no TYPICALLY" $
      succeeds (catalaOut (moduleOf (withoutDefault ruleGivenSrc)))
        `shouldSatisfy` (not . Text.isInfixOf "context ")

  ------------------------------------------------------------------------
  describe "docassemble: prefills a literal and refuses what it cannot, loudly" $ do
    it "reports a literal default as a prefill (DA-TYPICALLY), as before" $
      case Docassemble.lowerModule Docassemble.noSideInputs (moduleOf ruleGivenSrc) of
        Left es -> expectationFailure (show (map Docassemble.renderLowerError es))
        Right (_, report) -> map (.code) report.notes `shouldSatisfy` elem "DA-TYPICALLY"

    it "refuses an expression default rather than dropping it" $
      Docassemble.lowerModule Docassemble.noSideInputs (withComputedDefaults (moduleOf ruleGivenSrc))
        `shouldSatisfy` either (any (Text.isInfixOf "unsupported TYPICALLY default" . Docassemble.renderLowerError)) (const False)

  ------------------------------------------------------------------------
  -- The checker accepts a TYPICALLY on the field of a sum type's constructor
  -- (`Circle HAS radius IS A NUMBER TYPICALLY 1`). It is a fifth place a default
  -- can sit, and the survey that found four walked records only: Catala,
  -- docassemble and DMN dropped it with exit 0 and no note, which the exports
  -- README's "none of them drops it quietly" denied. A new kind of site has to
  -- reach each backend's fallback, whatever it is.
  describe "a constructor's field is the fifth place a TYPICALLY can sit" $ do
    let sum' = moduleOf conFieldSrc

    it "is found, owned by the constructor, with the sum type as the thing a backend asks about" $ do
      let found = sitesOf sum'
      map (.kind) found `shouldBe` [DefaultOnConstructorField]
      map (.name) found `shouldBe` ["radius"]
      map (.owner) found `shouldBe` [Just "Circle"]
      map describeSite found `shouldBe` ["the field `radius` of the constructor `Circle`"]

    it "Catala: says in the notes that it is dropped" $
      succeeds (catalaOut sum') `shouldSatisfy`
        Text.isInfixOf "field `radius` of the constructor `Circle` carries TYPICALLY 1, which is dropped"

    it "docassemble: prefills the follow-up question, and reports the prefill" $
      case Docassemble.lowerModule Docassemble.noSideInputs sum' of
        Left es -> expectationFailure (show (map Docassemble.renderLowerError es))
        Right (_, report) ->
          [ n.message | n <- report.notes, n.code == "DA-TYPICALLY" ] `shouldSatisfy` mentions "s_radius"

    it "docassemble: refuses an expression default there, as it does for any other" $
      Docassemble.lowerModule Docassemble.noSideInputs (withComputedDefaults sum')
        `shouldSatisfy` either (any (Text.isInfixOf "unsupported TYPICALLY default" . Docassemble.renderLowerError)) (const False)

    it "DMN and dmn-md: report it, and say that the payload of a sum type is not in the model" $ do
      let tc  = checked conFieldSrc
          drg = dmnDrg tc.tcdModule tc
          ns  = dmnTypicallyNotes drg
      map (.element) ns `shouldBe` ["Circle.radius"]
      map (.message) ns `shouldSatisfy` mentions "the field `radius` of the constructor `Circle` carries TYPICALLY 1"
      map (.message) ns `shouldSatisfy` mentions "the model keeps no payload for a sum type at all (see D-SUMTYPE)"
      length [ () | n <- (markdownReport drg).notes, n.code == "D-TYPICALLY" ] `shouldBe` 1

    it "OpenFisca: refuses the module, naming the field, rather than writing the enum without it" $
      refuses (openFiscaOf conFieldSrc) `shouldSatisfy`
        mentions "the field `radius` of the constructor `Circle` carries TYPICALLY 1, and OpenFisca writes an enum as its members alone"

    it "OpenFisca: says nothing of a sum type that carries no default (the control)" $
      refuses (openFiscaOf (Text.replace " TYPICALLY 1" "" conFieldSrc))
        `shouldSatisfy` (not . mentions "carries TYPICALLY")

    it "Blawx: reports it, as it does a record field" $ do
      let prg = succeeds (relational (conFieldDecl <> blawxSrc))
          ns  = relationalTypically prg
      map (.element) ns `shouldContain` ["radius"]
      map (.message) ns `shouldSatisfy` mentions "the field `radius` of the constructor `Circle` carries TYPICALLY 1, which is dropped"

    it "BPMN: reports it for a rule that handles the sum type, and for no other" $ do
      let ns = bpmnNotes (moduleOf conFieldBpmnSrc) "the duty"
      map (.element) ns `shouldBe` ["radius"]
      map (.message) ns `shouldSatisfy` mentions "the field `radius` of the constructor `Circle` carries TYPICALLY 1"
      -- a rule that never mentions Shape owes nothing for it
      bpmnNotes (moduleOf (conFieldBpmnSrc <> unrelatedRuleSrc)) "the unrelated duty" `shouldBe` []
