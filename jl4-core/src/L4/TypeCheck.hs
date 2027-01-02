{-# LANGUAGE ViewPatterns #-}
{-# LANGUAGE MultiWayIf #-}
{-# OPTIONS_GHC -Wno-unrecognised-pragmas #-}
{-# HLINT ignore "Redundant <$>" #-}
module L4.TypeCheck
  ( module X
  , HasName(..)
  , applyFinalSubstitution
  , combineEnvironmentEntityInfo
  , doCheckProgram
  , doCheckProgramWithDependencies
  , initialCheckState
  , initialCheckEnv
  , usualListCaps
  , isClausesBinding
  , isQuantifier
  -- the @IMPORT@s below a @§@ heading, which the checker rejects and a service
  -- that restores an older deployment logs; exported so that both use it
  , importsUnderHeadings
  , prettyCheckError
  , prettyCheckErrorWithContext
  , qualifiedOwner
  , prettyMissingPattern
  -- what the merge of 'checkExpr' tells values apart by; exported to be tested
  , headKey
  -- 'severity' is re-exported via @module X@ (it lives in
  -- L4.TypeCheck.Types now, next to candidate viability)
  --
  -- The combinators that put a whole 'CheckState' back, which a plural outcome
  -- ('CheckState.plural') has to survive; exported to be tested.
  , quietly
  , laterWordsOf
  , settleOneClause
  , speculatively
  -- The passes over JSONDECODE, run on every module checked; exported to be
  -- tested for what they cost a module that has none.
  , decodesAtTypeParameters
  , decodesWithoutType
  , moduleTypeParameters
  , zonkDecodeTargets
  )
  where

-- We perform scope checking and type checking in one go.
-- The reason is that we employ type-directed name resolution:
-- we allow the same identifier to be in scope several times,
-- with different types, and we allow references to be resolved
-- if only one of the available definitions fits. [We could
-- theoretically even allow ambiguity, and treat a definition
-- as being a multi-definition with several different valid
-- instantiations.]
--
-- Scope and type-checking runs as a three-phase pipeline that scans
-- all top-level declarations before inferring bodies, so forward
-- references among top-level definitions ARE possible (see
-- specs/done/SECTION-LEXICAL-SCOPING-SPEC.md). An earlier version of
-- this comment said the opposite ("forward references are not
-- possible"), and that stale sentence was reasoned from downstream:
-- it is what produced R5's false premise that no L4 module can spell
-- a requirement cycle (DMN-EXPORT-PROGRAM-MODEL-SPEC.md §6.4).
--
-- The result of scope- and type checking is a new program with
-- resolved names everywhere. So after this phase, the unique
-- numbers used in resolved names should be used for determining
-- what points where.
--
-- The resulting program also contains type annotations for
-- the inferred types of expressions (to be e.g. used in LSP hovering),
-- but note that these types can still contain inference variables.
--
-- Currently, one therefore also has to extract the final substitution
-- after type checking and apply this in order to get a properly
-- expanded type.
--
-- Notes on Type-Directed Name Resolution (TDNR):
--
-- The basic idea is that we perform name resolution based on types.
-- In principle, multiple entities of the same name can coexist in scope.
-- In a case where such a multi-entity is being referred to, we do not
-- immediately complain. Instead, we try all options, and decide later
-- which one to select.
--
-- There are a number of problems that arise due to this:
--
-- 1. There is a tension between the desire to continue after an error,
--    and the notion of multiple results. If we pursue an "abort on error"
--    strategy, we have an erroneous computation abort and automatically
--    try the next branch. If there's no successful result, we might still
--    have to decide how to combine / prefer between the several possible
--    errors, but it's otherwise fine.
--
--    However, if in principle we can (and want to be able to) continue
--    on every error, then how do we ever figure out which branch is best,
--    and also how do we make sure we do not get errors from branches not
--    selected?
--
--    The correct solution seems to be here to use some form of partiality
--    monad to tag results with errors, and then to prune based on errors.
--
-- 2. Binding groups and mutually recursive definitions. It is preferable
--    to check groups of mutually recursive bindings together, because it
--    leads to more possibilities with performing correct type inference.
--    However, how do we determine whether a group is mutually recursive
--    if name resolution depends on type checking? I still have to think
--    about this more, but it seems clear to me that we will have to
--    compromise somewhere.

import Base
import qualified Base.Map as Map
import qualified Base.Text as Text
import L4.Annotation
import L4.Names
import L4.Parser.ResolveAnnotation (pickDesc)
import L4.Parser.SrcSpan (inRange, prettySrcRange, prettySrcRangeM, SrcPos (..), SrcRange (..), zeroSrcPos)
import L4.Print (clauseBodies, docText, hasInferenceVariable, prettyLayout, prettyTypeForDisplay, printActionPattern, quotedName)
import Data.Ratio (denominator)
import L4.PeriodWords (periodWords)
import L4.Utils.Ratio (prettyRatio, prettyRatioExact)
import L4.Instant (isDatedStart)
import L4.Syntax
import L4.TypeCheck.Annotation
import L4.TypeCheck.Environment as X
import L4.TypeCheck.Types as X
import L4.TypeCheck.Unify
import L4.TypeCheck.With as X
import qualified L4.Utils.IntervalMap as IV
import L4.Lexer (FixityDirection (..), fixityHerald)
import L4.TypeCheck.Phrase (PhraseItem (..), PhraseReading (..), PhraseRule (..), Reading (..), readPhrase, readingClashes, readingItems)
import qualified L4.Lexer as Lexer
import qualified L4.ExactPrint as ExactPrint
import L4.Mixfix (MixfixInfo(..), MixfixPatternToken(..), extractMixfixInfo, canonicalMixfixName, firstKeyword, givenParamNames, isBinaryInfixPattern)
import qualified L4.Discharge as Discharge
import qualified L4.Export as Export

import Control.Applicative
import Data.Monoid
import Control.Monad.Extra (mapMaybeM)
import qualified Control.Monad.Extra as Extra
import Data.Either (partitionEithers)
import Data.Graph (SCC (..), stronglyConnComp)
import qualified Data.List as List
import qualified Data.List.NonEmpty as NE
import Data.Tuple.Extra (firstM)
import Data.List.Split (splitWhen)
import Optics ((%), (%~), (^.), (?~), gplate, toListOf)
import qualified Optics
import qualified Base.Set as Set
import Data.Function (on)
import Control.Exception (assert)
import Data.Char (isAlpha, isPrint)
import Text.Read (readMaybe)
import L4.Desugar (collectSectionBinderDecls, collectSectionBinderNames, desugarComputedFields, desugarSectionGivens, detectComputedFieldCycles, detectUnbracketedUpdates, detectMeansOnAlternativeFields, detectTypicallyOnComputedFields, detectMisattachedSectionGivens, detectRestatedSectionBinders, extractComputedFieldNames, openFields, openedFieldProjection, recordFieldTable, shadowCandidates)
import L4.Lint.Endings (ActRole (..), EndingNotice (..), LeadsOn (..), LestAdvice (..), Mind (..), Render (..), dueOnALastDay, endingNotices)
import L4.Lint.SiblingReads (CopiesOfARule (..), SiblingOperand (..), SiblingRead (..), copiesOfARule, siblingReads)
import L4.Lint.NotReach (bracketed)
import L4.Cycles (cycleNotices, libraryFile)
import L4.Cycles.Warning (cycleNoteText, cycleWarningText)

mkInitialCheckState :: Substitution -> CheckState
mkInitialCheckState substitution =
  MkCheckState
    { substitution
    , supply       = 0
    , infoMap      = IV.empty
    , nlgMap       = IV.empty
    , scopeMap     = IV.empty
    , descMap      = IV.empty
    , constBodies  = Map.empty
    , sectionPaths = Map.empty
    , deferredChoices = 0
    , plural       = False
    , bindLog      = []
    , bindLogLen   = 0
    , overloadedCallees = Map.empty
    , openedPhraseReads = Set.empty
    , openedCaptures = []
    , libraryChoices = []
    , builtinChoices = []
    , defaultedBuiltins = []
    , deferralMemo = Nothing
    , keptNames    = Map.empty
    }

mkInitialCheckEnv :: NormalizedUri -> Environment -> EntityInfo -> CheckEnv
mkInitialCheckEnv moduleUri environment entityInfo =
  MkCheckEnv
    { environment
    , entityInfo
    , errorContext = None
    , functionTypeSigs = Map.empty
    , declTypeSigs = Map.empty
    , declareDeclarations = Map.empty
    , assumeDeclarations = Map.empty
    , mixfixRegistry = emptyMixfixRegistry
    , computedFields = Map.empty
    , sectionBinderNames = Set.empty
    , sectionBinderDecls = Map.empty
    , fileDefinitions = Set.empty
    , visibleInputDefaults = Map.empty
    , importedOperatorInputs = Map.empty
    , importedImplicitReaders = Set.empty
    , importedUntypedAssumeReaders = Map.empty
    , inNonexhaustiveDecide = False
    , enclosingObligation = Nothing
    , heldBackBinders = []
    , toALastDay = Nothing
    , onJoinLine = False
    , datedTraceList = False
    , inGuard = False
    , inOwnSlots = False
    , moduleUri
    , sectionStack = []
    , listCaps = usualListCaps
    , localBindings = Set.empty
    , inputAt = Map.empty
    , keptPlaceholders = Set.empty
    , knownHeads = Map.empty
    , skipDeferred = False
    , actionPatternPos = NotInActionPattern
    , unlessOperand = Nothing
    , scopeDepth = 0
    , bindingDepths = Map.empty
    , openedPhraseItems = Map.empty
    , openedReads = Map.empty
    }

-- | Main entry point for scope- and type-checking.
--
-- Takes the program as input.
--
-- Produces:
--
-- - a list of errors or informational messages (for @#CHECK@ directives)
-- - a resolved and type-annotated version of the program
-- - the final substitution (for resolving type annotations in the program)
--
doCheckProgram :: NormalizedUri -> Module  Name -> CheckResult
doCheckProgram moduleUri = doCheckProgramWithDependencies initialCheckState (initialCheckEnv moduleUri)

initialCheckState :: CheckState
initialCheckState = mkInitialCheckState Map.empty

initialCheckEnv :: NormalizedUri -> CheckEnv
initialCheckEnv moduleUri = mkInitialCheckEnv moduleUri initialEnvironment initialEntityInfo

doCheckProgramWithDependencies :: CheckState -> CheckEnv -> Module  Name -> CheckResult
doCheckProgramWithDependencies checkState checkEnv program =
  let cycleErrors =
        [ MkCheckErrorWithContext (CyclicComputedFields recName cycleFlds) (WhileCheckingDeclare recName None)
        | (recName, cycleFlds) <- detectComputedFieldCycles program
        ]
        ++
        -- T1 (TYPICALLY-ONE-BEHAVIOUR-SPEC.md): a field with a MEANS clause is
        -- derived, so a TYPICALLY on it is never used. It used to be accepted
        -- as inert metadata; now that every other TYPICALLY is a default a
        -- construction takes, the one that cannot be is an error.
        [ MkCheckErrorWithContext (TypicallyOnComputedField fld) None
        | fld <- detectTypicallyOnComputedFields program
        ]
        ++
        -- L7 (Lane C, ruled 2026-10-12): a payload field of an enum
        -- constructor takes a TYPICALLY as a record field does, and cannot be
        -- computed, so a MEANS there is an error and not an ignored clause.
        [ MkCheckErrorWithContext (MeansOnAlternativeField con fld) None
        | (con, fld) <- detectMeansOnAlternativeFields program
        ]
        ++
        -- The dedent hazard of R4: a section binder pushed back to column 1
        -- silently becomes the next declaration's parameter. Reported only
        -- where the declaration makes no use of the name at all, which is the
        -- one shape that cannot be a deliberately written function signature.
        [ MkCheckErrorWithContext (MisattachedSectionGiven n mSection) None
        | (n, mSection) <- detectMisattachedSectionGivens program
        ]
        ++
        -- R2: one binder per name. A declaration's own GIVEN that restates a
        -- section binder would give the name two binders in one body once
        -- discharge makes the binder a parameter.
        [ MkCheckErrorWithContext (RestatedSectionBinder n) None
        | n <- detectRestatedSectionBinders program
        ]
        ++
        -- RECORD-UPDATE-SPEC R6: around a BUT WITH there are places where,
        -- without brackets, the program would read two ways and run the one
        -- the author may not have meant. Refused here, as the NOT above is,
        -- so that the rest of the module is still checked.
        [ MkCheckErrorWithContext (UpdateNeedsBrackets place site) None
        | (place, site) <- detectUnbracketedUpdates program
        ]
      -- R5 (IMPLICIT-PROPS-DESIGN §11.7), reported once the module is
      -- checked, because a name in a phrase is a read of the field only if
      -- the phrase reads it as a value ('phraseOutcome'), which the checker
      -- records ('CheckState.openedPhraseReads').
      --
      -- A field name two binders of one signature both open, read bare. Once
      -- at the read, naming every binder; and once at each binder after the
      -- first, so that the declaration that made the name ambiguous is marked
      -- too. The opening-site errors are deduplicated per (field, binders): a
      -- body that reads the name three times gets three read errors and one
      -- per later binder.
      --
      -- And the one silent rung of the rank: an opened field that outranks a
      -- 0-ary constructor or top-level definition of the same name. A
      -- warning, so nothing that checked before stops checking.
      openingErrors :: CheckState -> [CheckErrorWithContext]
      openingErrors st =
        [ MkCheckErrorWithContext (OpenedFieldCollisionAtRead c) None
        | c <- collisions
        ]
        ++
        [ MkCheckErrorWithContext (OpenedFieldCollisionAtOpening c b (fieldsOf c)) None
        | c <- nubBy (\ x y -> x.binders == y.binders) collisions
        , b <- drop 1 c.binders
        ]
        ++
        [ MkCheckErrorWithContext (CheckWarning (OpenedFieldShadowsDefinition s)) None
        | s <- nubBy (\ x y -> rangeOf x.fieldRead == rangeOf y.fieldRead) shadows
        ]
        ++
        -- A bare read whose input the checker did not find under the input's
        -- name, because something else answered to it (old
        -- smucclaw/l4-ide#982): loud, because the answer would otherwise come
        -- from the wrong thing, with nothing said. Found while checking
        -- ('checkOpenedRead').
        [ MkCheckErrorWithContext (OpenedFieldCaptured c) None
        | c <- nubBy (\ x y -> rangeOf x.fieldRead == rangeOf y.fieldRead) (reverse st.openedCaptures)
        , -- a read that two inputs both open is already an error naming both
          -- (above): its advice is the right one, and this one would
          -- contradict it
          rangeOf c.fieldRead `notElem` map (rangeOf . (.fieldRead)) collisions
        ]
        where
          readInPhrases =
            [ op | (r, op) <- Map.toList phraseOpenings, r `Set.member` st.openedPhraseReads ]
          collisions = fieldCollisions ++ mapMaybe (.collision) readInPhrases
          shadows = fieldShadows ++ mapMaybe (.shadow) readInPhrases
          -- Every field name one pair of binders collides on, in the order the
          -- reads were found, deduplicated by spelling.
          fieldsOf c =
            nubBy (\ a b -> rawName a == rawName b)
              [ c'.fieldRead | c' <- collisions, c'.binders == c.binders ]
      -- Section binders are elaborated LAST, so that the ASSUME each one becomes
      -- sits at the very head of its section's declaration list. Computed-field
      -- desugaring only ever inserts DECIDEs after a DECLARE, so the two passes
      -- do not interfere. Field opening runs over the result of both: it needs
      -- the computed-field DECIDEs to exist (their @_self@ binder opens like
      -- any other) and it reads the section GIVENs off the 'Section' node,
      -- which the elaboration leaves in place. Its record table is read off
      -- the ORIGINAL module and the import environment, so computed fields —
      -- which the first pass strips from their DECLARE — are still in it.
      (desugaredProgram, fieldCollisions, fieldShadows, phraseOpenings, readOpenings) =
        openFields (recordFieldTable checkEnv.entityInfo program)
          (shadowCandidates checkEnv.entityInfo program)
          (desugarSectionGivens (desugarComputedFields program))
      checkEnv' = checkEnv
        { computedFields = extractComputedFieldNames program
        , sectionBinderNames = collectSectionBinderNames program
        , sectionBinderDecls = collectSectionBinderDecls program
        , fileDefinitions = fileDefinitionNames program
        , openedPhraseItems = phraseOpenings
        , openedReads = readOpenings
        }
  in case runCheckUnique (checkProgram desugaredProgram) checkEnv' checkState of
    (w, s) ->
      let
        (errs, (rprog, topEnv, localMixfixRegistry)) = runWith w
      in
        -- might be nicer to be able to do this within the inferProgram call / at the end of it
        let env = extendEnv topEnv checkEnv
            -- A built-in meaning that was taken because nothing said what an
            -- input was (legalese/l4-ide#1526) is checked again now that the
            -- whole module has had its say.
            defaultErrors =
              [ MkCheckErrorWithContext (AmbiguousTermError c.used c.candidates) c.at
              | c <- reverse s.defaultedBuiltins
              , unsettledBuiltinChoice env.entityInfo s.substitution c
              ]
        in case runCheckUnique (traverse applySubst (cycleErrors ++ openingErrors s ++ errs ++ defaultErrors)) checkEnv s of
          (w', s') ->
            let (moreErrs, substErrs) = runWith w'
                -- Combine mixfix registry from imports with this module's local definitions
                -- so importing modules can use mixfix functions defined here
                combinedMixfixRegistry = unionMixfixRegistry localMixfixRegistry env.mixfixRegistry
                -- The checks on an @export that stay here (R-X4's assumed
                -- rule, a GIVEN that clashes with an ASSUME, and an ASSUME
                -- with no type written). What an @export may take and give
                -- back is checked by 'Export.checkExports', a pass of its own
                -- (#779).
                exportErrs =
                  Export.validateExportInputs rprog
                  ++
                  Export.validateExportUntypedAssumes
                    checkEnv.importedUntypedAssumeReaders rprog
                  ++
                  -- §11.19 / OF-7: the refusal comes BEFORE the closure. An
                  -- export that reaches an imported reader validates rows it
                  -- cannot evaluate; closing the collector over imports without
                  -- refusing first would only turn that into a parameter
                  -- demanded and then silently dropped.
                  Export.validateExportImplicitImports
                    checkEnv.importedImplicitReaders checkEnv.entityInfo rprog
                -- All three need the whole checked module: a read-set is not a
                -- fact about one body ('L4.Discharge').
                implicitErrs =
                  [ MkCheckErrorWithContext (UnreadImplicitSupply callee binder) None
                  | (callee, binder) <- Discharge.unreadImplicitSupplies rprog
                  ]
                  ++
                  [ MkCheckErrorWithContext (AmbiguousImplicitSupply callee binder) None
                  | (callee, binder) <- Discharge.ambiguousImplicitSupplies rprog
                  ]
                  ++
                  -- #960. Placeable here for the reason the type check cannot
                  -- do it: the deciding fact is the callee's read-set.
                  --
                  -- Both binders are re-spelled under their declaring sections,
                  -- for the same reason R3 does it below: the whole point of
                  -- this error is that two DIFFERENT binders share one
                  -- spelling, so printing them both bare would name the
                  -- problem and then hide it. That is the defect that sank
                  -- the reverted fix in legalese/l4-ide#369.
                  [ MkCheckErrorWithContext
                      (MisdeliveredImplicitSupply callee
                         (sectionQualifiedWith s'.sectionPaths checked)
                         (sectionQualifiedWith s'.sectionPaths receives))
                      None
                  | (callee, checked, receives) <- Discharge.misdeliveredImplicitSupplies rprog
                  ]
                  ++
                  -- R3's per-root check. The binders are re-spelled under their
                  -- declaring sections, because two candidates offered to the
                  -- reader under one spelling are no help at all.
                  [ MkCheckErrorWithContext
                      (AmbiguousRootBinders root (getName b0)
                         (map (sectionQualifiedWith s'.sectionPaths) bs))
                      None
                  | (root, bs@(b0 : _)) <- Discharge.ambiguousRootBinders rprog
                  ]
                -- smucclaw/l4-ide#1069: compound operands that can reach a
                -- read and a write of one ledger cell. Over the resolved
                -- module, because it follows the names an operand uses.
                siblingWarns =
                  [ MkCheckErrorWithContext (CheckWarning (SiblingLedgerRead sr)) None
                  | sr <- siblingReads rprog
                  ]
                  ++
                  -- legalese/l4-ide#1252: the same rule twice in one chain
                  -- of RAND, and it makes a record
                  [ MkCheckErrorWithContext (CheckWarning (SameRuleOnBothSides c)) None
                  | c <- copiesOfARule prettyLayout rprog
                  ]
                  ++
                  -- what an UNTIL or EXPIRES leaves behind (UNTIL-SPEC)
                  [ MkCheckErrorWithContext (CheckWarning (EndingRemark n)) None
                  | n <- endingNotices MkRender {expr = prettyLayout, pat = docText . printActionPattern, fulfilled = fulfilRef, constructor = isDeclared} rprog
                  ]
                operatorInputs =
                  defaultedInputs rprog s.defaultedBuiltins checkEnv.importedOperatorInputs
                isDeclared r = case Map.lookup (getUnique r) env.entityInfo of
                  Just (_, KnownTerm _ Constructor) -> True
                  _ -> False
                -- smucclaw/l4-ide#1078. Read by all three passes: a decode is either typed
                -- (its type is concrete), refused (it mentions one of these),
                -- or refused for want of a type ('decodesWithoutType').
                typeParams = moduleTypeParameters s'.substitution rprog
                decodeErrs = decodesAtTypeParameters s'.substitution typeParams rprog
                -- a rule with no deadline whose LEST an EXPIRES can reach, by a
                -- name used in its part
                onALastDay = dueOnALastDay rprog
                outOfReach = \ case
                  MkCheckErrorWithContext (CheckWarning (LestWithoutDeadline info)) _ | Just r <- info.range ->
                    not (onALastDay r)
                  _ -> True
                -- NORM-LOG-SPEC N4b, condition 2. Asked only of a module that
                -- reads the norm log (a names-only question), because the
                -- answer takes a walk over every expression.
                readSiteErrs = readsMatchingNoSite checkEnv.moduleUri rprog
                othersButNoType = filter outOfReach substErrs ++ moreErrs ++ exportErrs ++ implicitErrs ++ siblingWarns ++ decodeErrs ++ readSiteErrs
                -- smucclaw/l4-ide#993. Only on a module with no other error:
                -- an error elsewhere in a rule leaves the type of a decode it
                -- touches unsolved too (a misspelt field read from the
                -- result, say), and the author should be told about that
                -- error and not asked for a type they may have written. The
                -- error can be in the rule that uses the decode and not the
                -- rule that holds it, so a decode is not spared by the rule
                -- it is in. Mended, the next run says what remains.
                noTypeErrs
                  | any ((== SError) . severity) othersButNoType = []
                  | otherwise = decodesWithoutType s'.substitution typeParams rprog
                others = othersButNoType ++ noTypeErrs
                -- smucclaw/l4-ide#1075: the rules that start themselves again
                -- ('L4.Cycles.cycleNotices'). Only on a module with no error:
                -- the cycles of one that does not check are not worth a
                -- warning, and its types, which the walk reads, are not
                -- settled. 'libraryFile', not 'L4.Cycles.apiLibraryFile':
                -- in the editor @project:/prelude.l4@ may be the author's own
                -- file (decided by Claude 2026-11-22, pending Meng's review).
                cycleWarns
                  | any ((== SError) . severity) others = []
                  | otherwise =
                      let (ws, notes) = cycleNotices libraryFile
                            (applyFinalSubstitution s'.substitution (case rprog of MkModule _ u _ -> u))
                            env.entityInfo rprog
                      in [ MkCheckErrorWithContext (CheckWarning (CycleAlarm cw)) None | cw <- ws ]
                           ++ [ MkCheckErrorWithContext (EndsBecauseNoted n) None | n <- notes ]
                -- legalese/l4-ide#1567: a file refused because an input or
                -- local kept a name has errors that say nothing about it, so
                -- say at the name what would give it up. Only beside an error.
                keptNotes
                  | not (Map.null s.keptNames), any ((== SError) . severity) others =
                      keptNameNotes env s'.substitution rprog s.keptNames
                  | otherwise = []
            in MkCheckResult
              { program = zonkDecodeTargets s'.substitution typeParams rprog
              , operatorInputs
              , implicitReaders =
                  Discharge.implicitReaders checkEnv.importedImplicitReaders rprog
              , untypedAssumeReaders =
                  Export.untypedAssumeReaders checkEnv.importedUntypedAssumeReaders rprog
              , inputDefaults =
                  Map.union (moduleInputDefaults rprog) checkEnv.visibleInputDefaults
              , errors = map (noteDefaultedInput env.entityInfo operatorInputs) (others ++ cycleWarns) ++ keptNotes
              , substitution = s'.substitution
              , environment = env.environment
              , entityInfo = env.entityInfo
              , infoMap = s'.infoMap
              , nlgMap = s'.nlgMap
              , scopeMap = s'.scopeMap
              , descMap = s'.descMap
              , mixfixRegistry = combinedMixfixRegistry
              , sectionPaths = s'.sectionPaths
              }

-- | The notes beside the errors of a module for the names that an input or
-- local kept from a meaning outside the rule ('CheckState.keptNames',
-- legalese\/l4-ide#1567), in the order the names stand in. A note says what
-- keeps the name, which meanings it keeps out, and what to write. It offers no
-- type: which one it would be is not known where an application has forced a
-- function's type on the name, and following the definitions to find out can
-- take a time exponential in their number.
keptNameNotes
  :: CheckEnv -> Substitution -> Module Resolved -> Map (SrcRange, RawName) KeptName -> [CheckErrorWithContext]
keptNameNotes env subst rprog kept =
  [ MkCheckErrorWithContext (OutsideMeaningNotTaken (MkOutsideNote k.written (keptAsOf k) outside)) None
  | ((range, _), k) <- Map.toList kept
  , range.moduleUri == env.moduleUri
  , let outside = meaningsOf k
  , not (null outside)
  ]
  where
    exprs = Optics.toListOf (gplate @(Expr Resolved) Optics.% cosmosExpr) rprog

    whereDecides = [ d | Where _ _ ds <- exprs, LocalDecide _ d <- ds ]
    letDecides   = [ d | LetIn _ ds _ <- exprs, LocalDecide _ d <- ds ]
    decides      = Optics.toListOf (gplate @(Decide Resolved)) rprog <> whereDecides <> letDecides

    whereNames = Set.fromList
      [ getUnique r
      | MkDecide _ _ (MkAppForm _ n _ maka) _ <- whereDecides
      , r <- n : maybe [] (\ (MkAka _ as) -> as) maka
      ]

    givenNames (MkGivenSig _ givens) = [ getUnique g | MkOptionallyTypedName _ g _ _ <- givens ]

    inputs = Set.fromList $
      concat [ givenNames g <> map getUnique args | MkDecide _ (MkTypeSig _ g _) (MkAppForm _ _ args _) _ <- decides ]
        <> concat [ givenNames g | Lam _ g _ <- exprs ]

    -- a type can be written on an input and on a WHERE definition, and not on
    -- what else a rule gives a name to; where two of its names are spelled
    -- alike, a type on one of them does not help
    keptAsOf k = case Set.toList k.keepers of
      [u] | u `Set.member` inputs     -> KeptInput
          | u `Set.member` whereNames -> KeptDefinition
      _ -> KeptOtherName

    meaningsOf k =
      List.sortOn (\ m -> (fmap (.moduleUri) m.at /= Just env.moduleUri, m.at)) $
        mapMaybe meaningOf (Map.elems k.others)

    -- A definition further down the file was still of unknown type where the
    -- name was met, so it was taken down as one that could be applied. By now
    -- its type is known, and one that is no function is no meaning to offer.
    meaningOf r = case Map.lookup (getUnique r) env.entityInfo of
      Just (_, KnownTerm t tk) | mayBeFunction env (substituteInfVars subst t) ->
        Just MkOutsideMeaning { sort = tk, ofType = belongsTo tk t, at = rangeOf (getOriginal r) }
      _ -> Nothing

    belongsTo tk = \ case
      Forall _ _ t -> belongsTo tk t
      Fun _ args result
        | tk == Constructor -> headOf result
        | tk == Selector || tk == ComputedSelector
        , [MkOptionallyNamedType _ _ record] <- args -> headOf record
      _ -> Nothing

    headOf = \ case
      TyApp _ n _ -> Just (getActual n)
      _           -> Nothing

-- | The reads of the norm log whose pattern matches no norm of the module
-- (NORM-LOG-SPEC N4b, condition 2; built by Claude 2026-11-24, pending Meng's
-- review). A read matches a norm by its modal and the constructor of its
-- action; a norm whose action is not written as a constructor is taken to
-- match any pattern, so that the error is raised only when it is certain.
--
-- Only a pattern whose constructor this module declares is asked: a norm that
-- names it can be written in this module alone, because no module this one
-- imports can name what it has not yet declared. A pattern naming a
-- constructor an import declares is not asked, since the checker does not
-- carry an import's norms, and the read is then simply not checked (the
-- reader answers "no" for it, which is the silent case NORM-LOG-SPEC §6.5
-- lists).
readsMatchingNoSite :: NormalizedUri -> Module Resolved -> [CheckErrorWithContext]
readsMatchingNoSite uri m
  | not (moduleReadsNormLog m) = []
  | otherwise =
      [ MkCheckErrorWithContext (ReadNormRefused (ReadMatchesNoSite (rawName (getOriginal con))) (fmap getActual e)) None
      | e@(ReadNorm _ _ _ _ modal con _ _ _) <- exprs
      , (getUnique con).moduleUri == uri
      , not (any (matches modal con) sites)
      ]
  where
    exprs = Optics.toListOf (gplate @(Expr Resolved) Optics.% cosmosExpr) m
    sites = [ (a.modal, siteHead a.action) | Regulative _ d <- exprs, let a = d.action ]
    siteHead = \ case
      PatApp _ n _ -> Just (rawName (getOriginal n))
      _            -> Nothing
    matches modal con (siteModal, siteCon) =
      sameModal modal siteModal && maybe True (== rawName (getOriginal con)) siteCon
    sameModal a b = norm a == norm b
    norm = \ case { DDo -> DMust; other -> other }

-- | Resolve the type each JSONDECODE node decodes into, with this module's
-- final substitution, wherever that type comes out concrete
-- (smucclaw/l4-ide#1078).
--
-- The evaluator decodes at the type on the annotation of the node that
-- applies JSONDECODE ('L4.EvaluateLazy.Machine', the 'App' case), and a bare
-- @JSONDECODE@ passed as a function carries its own. That annotation is
-- written while the node is checked. In an inferred position (a CONSIDER's
-- scrutinee, an argument to a polymorphic function, a definition with no
-- signature) the rest of the definition has not fixed the type yet, so it
-- holds an inference variable; nothing else applies the substitution to the
-- module the evaluator runs, and the decoder, handed an inference variable,
-- decoded untyped, which turns a JSON object into NOTHING inside a RIGHT.
--
-- Only JSONDECODE nodes are touched: every other reader of a node's type
-- applies the substitution itself, when it reads it. A module with no
-- JSONDECODE is returned as it is, not rebuilt ('mentionsJsonDecode').
--
-- The substitution is this module's own. Inference variables are numbered
-- per module, so an importer's substitution would resolve this module's
-- variables to unrelated types of its own, with no error.
--
-- A type that is not concrete keeps the annotation it had, exactly, and with
-- it the behaviour it had. Concrete means no inference variable is left, and
-- no type parameter: a name some @GIVEN a IS A TYPE@ in this module binds
-- ('moduleTypeParameters'). A decode at a type parameter is refused instead
-- ('decodesAtTypeParameters'); one at a type nothing fixes is refused too
-- ('decodesWithoutType').
zonkDecodeTargets :: Substitution -> Set Unique -> Module Resolved -> Module Resolved
zonkDecodeTargets subst typeParams m
  | mentionsJsonDecode m =
      overJsonDecodeExprs (Optics.transformOf (gplate @(Expr Resolved)) zonkNode) m
  | otherwise = m
  where
    zonkNode e = case e of
      App ann r es
        | getUnique r == jsonDecodeUnique
        , Just (TypeInfo ty k) <- ann ^. annInfo
        , let ty' = substituteInfVars subst ty
        , concrete ty' ->
            App (Optics.set annInfo (Just (TypeInfo ty' k)) ann) r es
      _ -> e
    concrete = \ case
      Type _ -> False
      TyApp _ n ts -> not (Set.member (getUnique n) typeParams) && all concrete ts
      Fun _ onts t -> all (concrete . optionallyNamedTypeType) onts && concrete t
      Forall {} -> False
      InfVar {} -> False

-- | Refuse each JSONDECODE applied to its text whose type to decode into,
-- resolved with this module's final substitution, mentions a type parameter
-- (smucclaw/l4-ide#1078, option C; decided by Claude 2026-11-21, pending Meng's
-- review).
--
-- A type parameter has no value when the rules run ('matchGivens' in
-- 'L4.EvaluateLazy.Machine' keeps only the other inputs), so the decoder has
-- nothing to decode into. Before this check such a decode ran untyped, and
-- gave a value of the wrong type with no error: a JSON object became NOTHING,
-- an enumeration's name stayed a STRING. That was right only when the JSON's
-- own type happened to be the one the rule was used at, as for a number used
-- as a NUMBER.
--
-- The type parameters are 'moduleTypeParameters', the same set that keeps
-- 'zonkDecodeTargets' from treating a type as concrete, so a decode it leaves
-- alone because of a type parameter is refused here. One whose type is only
-- unsolved (nothing in the module says what it is) is the business of
-- 'decodesWithoutType', in the module that holds it; the importers of a
-- module so refused are told it has errors.
--
-- A bare @JSONDECODE@, handed on as a function at a type that mentions a
-- type parameter, is refused too, with its own message (decided by Claude
-- 2026-11-21, pending Meng's review). It decodes at the type of whatever finally
-- applies it ('L4.EvaluateLazy.Machine', the 'App' case): right where that is
-- written down, as in @decode s@ under @GIVETH AN EITHER STRING Tree@, and
-- untyped where it is a type parameter again, as inside the prelude's @map@.
-- Nothing here can tell which of the two a use will be.
decodesAtTypeParameters :: Substitution -> Set Unique -> Module Resolved -> [CheckErrorWithContext]
decodesAtTypeParameters subst typeParams m =
  [ MkCheckErrorWithContext err None
  | mentionsJsonDecode m
  , App ann r es <- jsonDecodeNodes m
  , Just (TypeInfo ty _) <- [ann ^. annInfo]
  , let ty' = substituteInfVars subst ty
  , let target = if null es then ty' else decodedInto ty'
  , let params = nubOrdOn getUnique (filter (\ n -> Set.member (getUnique n) typeParams) (typeHeads target))
  , not (null params)
  , let err
          | null es = JsonDecodePassedAtTypeParameter r target params (givethToRewrite r params)
          | otherwise = JsonDecodeAtTypeParameter r target params
  ]
  where
    -- For a bare JSONDECODE refused here, the innermost definition around it
    -- whose GIVETH mentions one of the type parameters: writing the type
    -- there is the fix its message shows. Read only for such a JSONDECODE,
    -- so no other module walks its definitions for it.
    givethToRewrite r params =
      case [ ((d, rangeOf gann, gty), dr.start)
           | Just here <- [rangeOf r]
           , MkDecide dann (MkTypeSig _ _ (Just (MkGivethSig gann gty))) (MkAppForm _ d _ _) _ <- everyDecide
           , Just dr <- [rangeOf dann]
           , inRange here.start dr
           , any (\ n -> getUnique n `elem` map getUnique params) (typeHeads gty)
           ] of
        [] -> Nothing
        found -> case List.sortOn (\ (_, st) -> (negate st.line, negate st.column)) found of
          (innermost, _) : _ -> Just innermost
          [] -> Nothing
    everyDecide = Optics.toListOf (gplate @(Decide Resolved) Optics.% Optics.cosmosOf (gplate @(Decide Resolved))) m

-- | The @T@ of the @EITHER STRING T@ an applied JSONDECODE gives.
decodedInto :: Type' Resolved -> Type' Resolved
decodedInto = \ case
  TyApp _ e [_, t] | getUnique e == eitherUnique -> t
  t -> t

-- | Refuse each JSONDECODE, applied or handed on, whose type to decode into
-- nothing in the module fixes (smucclaw/l4-ide#993; ruled by Meng 2026-12-29:
-- an error in @l4 check@).
--
-- Such a decode has no type to go by when the rules run: the type is the one
-- the result is used as ('zonkDecodeTargets'), and where the checker's final
-- substitution leaves an inference variable in it, nothing says what that is.
-- It read the JSON untyped, and untyped it can build no record: a JSON object
-- came back as @NOTHING@ inside a @RIGHT@, with no message, and exit 0. A
-- number, a string, a boolean and a list of them read right, and are refused
-- all the same, because the type to say is the same one line either way and
-- the rule that works for them is the rule that works for the rest.
--
-- A type that mentions a type parameter is the business of
-- 'decodesAtTypeParameters', which has its own message and runs first.
--
-- What is not refused is a decode with a type the module fixes, wherever the
-- rest of the definition says it ('zonkDecodeTargets' resolves those).
decodesWithoutType :: Substitution -> Set Unique -> Module Resolved -> [CheckErrorWithContext]
decodesWithoutType subst typeParams m =
  [ MkCheckErrorWithContext (JsonDecodeWithoutType r ty') None
  | mentionsJsonDecode m
  , App ann r es <- jsonDecodeNodes m
  , Just (TypeInfo ty _) <- [ann ^. annInfo]
  , let ty' = substituteInfVars subst ty
  , let target = if null es then ty' else decodedInto ty'
  , unsolved target
  , not (any (\ n -> Set.member (getUnique n) typeParams) (typeHeads target))
  ]
  where
    -- Does an inference variable remain anywhere in the type?
    unsolved = \ case
      InfVar {} -> True
      TyApp _ _ ts -> any unsolved ts
      Fun _ onts t -> any (unsolved . optionallyNamedTypeType) onts || unsolved t
      Forall _ _ t -> unsolved t
      Type _ -> False

-- | Does the module use JSONDECODE anywhere? The passes
-- above ask this first and do nothing more when the answer is no, as it is
-- for nearly every module, the prelude included, because they run on every
-- module checked.
-- The ledger service checks a module per request under a memory limit
-- (@--ledger-max-eval-memory-mb@, 8192 MB by default) that some of
-- @jl4-service-test@'s requests come close to, and three of them went over
-- it while JSONDECODE's passes walked every expression of every module
-- (smucclaw/l4-ide#1078).
--
-- Read from the names alone, as 'warnRenamedBuiltins' reads them. Measured
-- 2026-11-22 with @l4 check +RTS -s@ on @jl4-core/libraries/prelude.l4@,
-- over the 1,377 MB that check allocates without them: asking this adds
-- about 1 MB each time. A walk over every expression added 787 MB through
-- @Optics.cosmosOf@, and 561 MB through 'cosmosExpr' with the optic bound
-- once at the top level. Written where it is used, the same 'cosmosExpr'
-- walk added 41 MB in two builds and 561 MB in a third, so it cannot be
-- relied on to be cheap: keep this question in front of it.
mentionsJsonDecode :: Module Resolved -> Bool
mentionsJsonDecode = Optics.anyOf (gplate @Resolved) (\ r -> getUnique r == jsonDecodeUnique)

-- | Each JSONDECODE node of a module, applied or bare. Only the declarations
-- that name JSONDECODE are walked ('overJsonDecodeExprs' says why).
jsonDecodeNodes :: Module Resolved -> [Expr Resolved]
jsonDecodeNodes m =
  [ e
  | piece <- modulePieces m
  , any (\ r -> getUnique r == jsonDecodeUnique) (pieceNames piece)
  , top <- either exprs exprs piece
  , e <- Optics.toListOf cosmosExpr top
  , isJsonDecode e
  ]
  where
    exprs :: Optics.GPlate (Expr Resolved) x => x -> [Expr Resolved]
    exprs = Optics.toListOf (gplate @(Expr Resolved))

-- | A module in the pieces the passes over JSONDECODE look into one at a time:
-- each section's GIVEN, and each declaration, sections opened up. Every
-- expression and every binder of the module is in exactly one piece.
modulePieces :: Module Resolved -> [Either (GivenSig Resolved) (TopDecl Resolved)]
modulePieces (MkModule _ _ s) = section s
  where
    section (MkSection _ _ _ given decls) = map Left (maybeToList given) <> concatMap decl decls
    decl = \ case
      Section _ sub -> section sub
      d -> [Right d]

-- | Every name in a piece, read through its derived 'Foldable'.
pieceNames :: Either (GivenSig Resolved) (TopDecl Resolved) -> [Resolved]
pieceNames = either toList toList

-- | Apply a function to every outermost expression of each declaration of a
-- module that names JSONDECODE, sections opened up, and of each section's
-- GIVEN that does (its TYPICALLY defaults are expressions); everything else is
-- kept as it is.
--
-- Which declarations name it is asked of each one's names ('namesJsonDecode',
-- through its derived 'Foldable'), and only those are walked by 'gplate'. A walk
-- of the whole module costs more than the question, and how much more depends
-- on how GHC compiles the walk: on 400 rules with one JSONDECODE, the same
-- 'cosmosExpr' walk allocated 46 MB in one place and 408 MB in another
-- (jl4-core-test JsonDecodeCostSpec, 2026-11-22).
overJsonDecodeExprs :: (Expr Resolved -> Expr Resolved) -> Module Resolved -> Module Resolved
overJsonDecodeExprs f (MkModule ann uri s) = MkModule ann uri (section s)
  where
    section (MkSection sann n aka given decls) =
      MkSection sann n aka (fmap givenSig given) (map decl decls)
    givenSig g
      | namesJsonDecode g = Optics.over (gplate @(Expr Resolved)) f g
      | otherwise = g
    decl = \ case
      Section dann sub -> Section dann (section sub)
      d | namesJsonDecode d -> Optics.over (gplate @(Expr Resolved)) f d
        | otherwise -> d

-- | Does this name JSONDECODE anywhere, read from its names alone?
namesJsonDecode :: Foldable t => t Resolved -> Bool
namesJsonDecode = any (\ r -> getUnique r == jsonDecodeUnique)

isJsonDecode :: Expr Resolved -> Bool
isJsonDecode = \ case
  App _ r _ -> getUnique r == jsonDecodeUnique
  _ -> False

-- | Every type parameter of a module: each name a @GIVEN a IS A TYPE@ binds
-- ('isQuantifier'), wherever it is, in a top-level or local definition, a
-- lambda or a section's GIVEN. Found from the binders themselves, not from the
-- absence of a declaration, because a type declared under a @§@ can be absent
-- from a table too.
--
-- All of the module's, not only those in scope at a node: a definition with
-- no signature can be given a type parameter of the definition that uses it,
-- as @DECIDE d IS JSONDECODE …@ is by a CONSIDER on @d@ under
-- @GIVETH AN EITHER STRING a@ in another definition (measured 2026-11-21).
-- That ruling stands: such a rule is an ordinary rule, and may leave its types
-- out. What changed (decided by Claude 2026-12-26, pending Meng's review) is
-- that a rule that says @IS A TYPE@ cannot leave a type out of its own
-- ('RuleLeavesTypesOut'), and that a later use of an ordinary rule that was
-- fixed to such a type variable is reported by name
-- ('UntypedRuleBoundToTypeVariable') instead of as an internal fault.
--
-- Only those that the type of one of its JSONDECODEs mentions are collected,
-- because they are all that the passes ask about. Such a name is made in
-- this module, so a name made elsewhere (a builtin or an import) is not one,
-- and only the parts of the module that name one of the others are walked
-- ('modulePieces'). On 400 rules with one JSONDECODE, at a type made of
-- builtins, walking every binder of the module allocated 84 MB, 3.6% of
-- checking it (jl4-core-test JsonDecodeCostSpec, 2026-11-22).
moduleTypeParameters :: Substitution -> Module Resolved -> Set Unique
moduleTypeParameters subst m@(MkModule _ uri _) = Set.fromList
  [ getUnique n
  | not (Set.null candidates)
  , piece <- modulePieces m
  , any (\ r -> Set.member (getUnique r) candidates) (pieceNames piece)
  , otn <- either binders binders piece
  , Left n <- [isQuantifier otn]
  , Set.member (getUnique n) candidates
  ]
  where
    candidates = Set.fromList
      [ getUnique h
      | App ann _ _ <- jsonDecodeNodes m
      , Just (TypeInfo ty _) <- [ann ^. annInfo]
      , h <- typeHeads (substituteInfVars subst ty)
      , (getUnique h).moduleUri == uri
      ]
    binders :: Optics.GPlate (OptionallyTypedName Resolved) x => x -> [OptionallyTypedName Resolved]
    binders = toListOf (gplate @(OptionallyTypedName Resolved) Optics.% Optics.cosmosOf (gplate @(OptionallyTypedName Resolved)))

-- | Returns: (resolved module, top-level CheckInfo, mixfix registry from this module)
checkProgram :: Module Name -> Check (Module Resolved, [CheckInfo], MixfixRegistry)
checkProgram written = do
  -- 'withScanTypeAndSigEnvironment', with two steps between scanning the
  -- types and scanning the definitions: once every synonym body is
  -- resolved, a cycle among them is found and its members are given no body
  -- ('quarantineResolvedSynonymCycles'); and once the module's constructors
  -- are known, a run of clauses that the parser grouped on bare names alone
  -- is told apart from a run of overloads ('separateOverloads').
  rdeclares <- scanDeclares scanTyDeclModule inferTyDeclModule written
    >>= quarantineResolvedSynonymCycles
  withDeclares rdeclares do
    module' <- separateOverloads written
    warnClauseArityChange module'
    rejectImportsUnderHeadings module'
    rdecides <- scanFunSigModule module'
    paths <- use #sectionPaths
    withDecides paths rdecides do
      -- Every binding made from here on is local, inside a body: see
      -- 'scopeDepth'.
      (rprog, topEnv) <- local (set #scopeDepth 1) (withCheckedFieldDefaults module' (inferProgram module'))
      warnRenamedBuiltins rprog
      warnDatedTimeOfTheAction rprog
      -- Build the mixfix registry from THIS module's function signatures
      -- so it can be propagated to importing modules
      let localMixfixRegistry = buildMixfixRegistry rdecides
      pure (rprog, topEnv, localMixfixRegistry)

-- | Warn about a definition that looks like one more clause of the group above
-- it and is not: it has the group's name and no GIVEN of its own, and another
-- number of inputs than the group has patterns.
--
-- @DECIDE f Red IS 1@, @DECIDE f c IS 2@ and @DECIDE f Red Blue IS 3@: the
-- parser gathers the clauses that have the same name and the same number of
-- patterns, so the third is read as a definition of its own, which takes two
-- inputs and calls them @Red@ and @Blue@. It checks, and @f Green Red@ gives
-- 3. A GIVEN of its own would have said that a rule of its own is meant, so a
-- definition with one is not asked about. Only a definition that is not itself
-- a group is: two or more clauses with a distinguishable pattern are a
-- deliberate rule. Run on the module as 'separateOverloads' leaves it, so a
-- run of overloads is not mistaken for a group.
warnClauseArityChange :: Module Name -> Check ()
warnClauseArityChange (MkModule _ _ sec) = goSection sec
  where
    goSection (MkSection _ _ _ _ decls) = do
      for_ (zip decls (drop 1 decls)) \ case
        (Decide _ (MkDecide gann _ (MkAppForm _ ghd _ _) _), Decide _ (MkDecide dann (MkTypeSig _ (MkGivenSig _ []) Nothing) (MkAppForm _ hd args _) _))
          | Just matrix <- view annPmMatrix gann
          , Nothing <- view annPmMatrix dann
          , rawName hd == rawName ghd
          , length args /= length matrix.scrutinees
          , Just r <- rangeOf hd ->
              addWarning (ClauseArityChanged r hd (length matrix.scrutinees) args)
        _ -> pure ()
      for_ decls \ case
        Section _ sub -> goSection sub
        _ -> pure ()

-- | An error for each @IMPORT@ that stands below a @§@ heading, at any depth.
--
-- The modules a file imports are found from the declarations at the top of its
-- root section ('L4.Import.Resolution.extractImportNames' reads them with
-- 'foldTopDecls', which does not go down into a heading), so an @IMPORT@ under
-- a heading was never read: its module was not looked for, a module that does
-- not exist checked clean, and a name meant for it could be found in another
-- import instead (legalese\/l4-ide#1437). The checker does go into headings, so
-- it is here that the @IMPORT@ is seen. It is still not read, as the
-- documentation says it is not; it is refused, with the line to move.
--
-- An @IMPORT@ lower down with no heading above it is at the top of the root
-- section, is read, and is not touched. Decided by Claude 2026-12-26, pending
-- Meng's review.
rejectImportsUnderHeadings :: Module Name -> Check ()
rejectImportsUnderHeadings m =
  for_ (importsUnderHeadings m) \ (modName, mimport) ->
    addError (ImportUnderHeading modName mimport (firstHeadingRange m))

-- | The @IMPORT@s that stand below a @§@ heading, at any depth, in the order
-- they are written: each one's module name as it would be written (with
-- backticks where it needs them) and the range of the @IMPORT@.
--
-- This is the one place that says which @IMPORT@s these are. The checker
-- reports each of them ('rejectImportsUnderHeadings'), and a service that
-- keeps a deployment stored before that error existed, and does not refuse
-- it for these, uses it to log a warning for each, so the two cannot disagree.
-- What counts is whether the layout puts the @IMPORT@ inside a section: one at
-- the left margin after a section whose body is indented is at the top of the
-- root section, and is not listed.
importsUnderHeadings :: Module Name -> [(Text, Maybe SrcRange)]
importsUnderHeadings (MkModule _ _ (MkSection _ _ _ _ decls)) =
  concat [ underHeading sub | Section _ sub <- decls ]
  where
    underHeading (MkSection _ _ _ _ under) = concat
      [ case d of
          Import _ (MkImport a n _) -> [(prettyLayout n, rangeOf a)]
          Section _ sub -> underHeading sub
          _ -> []
      | d <- under
      ]

-- | The range of the first @§@ heading of a module that has one, which is
-- named in the error for an @IMPORT@ below it. The error is reported whether
-- or not a heading has a range.
firstHeadingRange :: Module Name -> Maybe SrcRange
firstHeadingRange (MkModule _ _ (MkSection _ _ _ _ decls)) =
  listToMaybe [ r | Section ann _ <- decls, Just r <- [rangeOf ann] ]

-- | One 'RenamedBuiltin' warning for each place a renamed built-in is written
-- with its old spelling (Note [Renamed built-ins] in
-- "L4.TypeCheck.Environment").
--
-- It runs once, over the checked module, rather than where a name is
-- resolved: overload resolution may check an expression more than once and
-- keep only one attempt's diagnostics, which would repeat or drop a warning
-- raised there. A place is counted once even if the tree holds two copies of
-- its reference, because the warnings are keyed by the range written.
warnRenamedBuiltins :: Module Resolved -> Check ()
warnRenamedBuiltins rprog =
  for_ (Map.toList sites) \ (r, (old, new)) -> addWarning (RenamedBuiltin r old new)
  where
    sites =
      Map.fromList
        [ (r, (old, nameToText new))
        | Ref written u _ <- toListOf (gplate @Resolved) rprog
        , (u', old, new) <- renamedBuiltins
        , u == u'
        , rawName written == NormalName old
        , Just r <- [rangeOf written]
        ]

-- | Warn about a guard that compares THE TIME OF THE ACTION with a number below
-- 365, in a rule that a @#TRACE@ starting on a date runs.
--
-- On a dated trace the time of the action is a day number ('L4.Instant'), and
-- no date from 1 January 0001 on has a day number below 365 (calendar.l4's
-- floor, U2 condition 2), so
-- @PROVIDED THE TIME OF THE ACTION <= 10@ holds on no date at all: the rule
-- written for a number trace never fires, and nothing said so. Assumed, not
-- ruled: the floor, and that a rule is run by a trace when the trace's contract
-- expression names it, directly or through the rules it names. Rules from an
-- imported module are not followed, and neither is a number that reaches the
-- guard through a function's argument; a number trace is not warned about, and
-- neither is a comparison of a difference, such as
-- @THE TIME OF THE ACTION - start <= 10@, which is the form that reads on
-- a date.
--
-- The question asked first, whether any trace is dated, costs a walk over the
-- directives only, as for 'mentionsJsonDecode', since this runs on every module.
warnDatedTimeOfTheAction :: Module Resolved -> Check ()
warnDatedTimeOfTheAction rprog
  | null datedRoots = pure ()
  | otherwise = for_ (Map.toList sites) \ (r, (op, n, always)) -> addWarning (DatedTimeOfTheAction (Just r) op n always)
  where
    pieces = modulePieces rprog
    datedRoots =
      [ e | Right (Directive _ (Contract _ e rt _)) <- pieces, isDatedStart rt ]
    bodies :: Map.Map Unique (Expr Resolved)
    bodies = Map.fromList
      [ (getUnique n, body) | Right (Decide _ (MkDecide _ _ (MkAppForm _ n _ _) body)) <- pieces ]
    reachable = go Set.empty (concatMap names datedRoots)
      where
        names = map getUnique . toList
        go seen [] = [ b | (u, b) <- Map.toList bodies, u `Set.member` seen ]
        go seen (u : rest)
          | u `Set.member` seen = go seen rest
          | otherwise = go (Set.insert u seen) (maybe [] names (Map.lookup u bodies) <> rest)
    sites =
      Map.fromList
        [ (r, (op, n, always))
        | root <- datedRoots <> reachable
        , e <- toListOf cosmosExpr root
        , Just (op, n, always) <- [smallComparison e]
        , Just r <- [rangeOf e]
        ]
    smallComparison :: Expr Resolved -> Maybe (Text, Rational, Bool)
    -- the checker has turned each comparison into the application of its
    -- operator ('desugarBinOpToFunction'), one operator for each type
    smallComparison = \ case
      App _ f [a, b]
        | u `elem` leqUniques -> cmp "<=" ">=" a b (<=)
        | u `elem` geqUniques -> cmp ">=" "<=" a b (>=)
        | u `elem` ltUniques -> cmp "<" ">" a b (<)
        | u `elem` gtUniques -> cmp ">" "<" a b (>)
        | u == equalsUnique -> cmp "EQUALS" "EQUALS" a b (==)
        where u = getUnique f
      _ -> Nothing
    -- the comparison on a day number far above any small n, read with the
    -- noun first: the operator as written when it is, turned round when not
    cmp op turned a b f = case (a, b) of
      (Lifecycle _ LifecycleInstant, Lit _ (NumericLit _ n)) | n < 365 -> Just (op, n, f big n)
      (Lit _ (NumericLit _ n), Lifecycle _ LifecycleInstant) | n < 365 -> Just (turned, n, f n big)
      _ -> Nothing
    big = 739981 :: Rational

-- | Turn each run of clauses that the parser grouped only because their bare
-- names differ ('L4.Parser.decidePatternMatch') back into the separate
-- definitions it would have been without clause groups, when none of those
-- names is a constructor.
--
-- The parser groups @DECIDE f TRUE IS 1@ / @DECIDE f FALSE IS 0@, and also
-- @show n MEANS n + 1@ / @show b MEANS b AND TRUE@, because a bare name in a
-- pattern could be a constructor or a new name, and only resolving it tells
-- which. The second run is two overloads, told apart by their types; read as
-- one group, its first clause matched every input and the second was never
-- used, and a file that runs on @main@ did not check. So here, where
-- constructors are known: a run in which no pattern is a literal, an applied
-- constructor or a name that resolves to a constructor is checked as the
-- definitions it is made of, the first with the run's signature and the rest
-- with none, as the parser reads them when it does not group them, and each
-- with its own clause's head, @AKA@ and annotations ('PmMatrixClause'). A run
-- with a name that is a constructor stays a group, misspellings included:
-- @Red@ / @Gren@ / @Blue@ is a group whose @Gren@ binds a new name, and
-- whose last clause is reported as never used.
--
-- A name that is its column's own input matches anything rather than naming
-- a constructor, as the desugarer reads it ('patAlwaysMatchesAs'), so it is
-- not asked about. Only top-level definitions are ever grouped.
separateOverloads :: Module Name -> Check (Module Name)
separateOverloads (MkModule mann uri sec) = MkModule mann uri <$> goSection sec
  where
    goSection (MkSection sann mn maka mgiven decls) =
      MkSection sann mn maka mgiven . concat <$> traverse goDecl decls
    goDecl = \ case
      Decide tann d -> overloadsOf d >>= \ case
        Just (d1 : ds) -> pure (Decide tann d1 : map (Decide emptyAnno) ds)
        _ -> pure [Decide tann d]
      Section sann sub -> List.singleton . Section sann <$> goSection sub
      other -> pure [other]

    overloadsOf :: Decide Name -> Check (Maybe [Decide Name])
    overloadsOf (MkDecide ann sig (MkAppForm aann hd _ _) body) =
      case view annPmMatrix ann of
        Just matrix
          | let patterns = map (.patterns) matrix.clauses
          , length patterns >= 2
          , Just names <- traverse (traverse barePatternName) patterns -> do
              let asked = [ n | ns <- names, (s, n) <- zip matrix.scrutinees ns, rawName n /= rawName s ]
              anyConstructor <- or <$> traverse (fmap isJust . quietly . resolveConstructor) asked
              pure if anyConstructor then Nothing else do
                bodies <- clauseBodies matrix.scrutinees patterns body
                guard (length bodies == length names)
                pure
                  [ if i == 0
                      then MkDecide (set annPmMatrix Nothing ann) sig (MkAppForm aann hd ns cl.clauseAka) b
                      else MkDecide (clauseAnno cl b) noSignature (MkAppForm emptyAnno cl.clauseHead ns cl.clauseAka) b
                  | (i, cl, ns, b) <- List.zip4 [0 :: Int ..] matrix.clauses names bodies
                  ]
        _ -> pure Nothing

    barePatternName = \ case
      PatApp _ n [] -> Just n
      _ -> Nothing

    noSignature = MkTypeSig emptyAnno (MkGivenSig emptyAnno []) Nothing


    -- From the clause's head to the end of its body: the key under which its
    -- signature is found ('scanFunSigDecide'), distinct for every clause.
    clauseSpan cl b = do
      h <- cl.headRange
      r <- rangeOf b
      pure MkSrcRange { start = h.start, end = r.end, length = h.length + r.length, moduleUri = h.moduleUri }

    -- A location without tokens, read off a hole as a name's is
    -- ('L4.Parser.givenInputBinding'); the tokens stay with the first
    -- definition, whose annotation holds the whole run's.
    rangedAnno r = mkAnno [mkHoleWithSrcRangeHint r]

    -- A later definition carries what was written for its own clause: the
    -- @\@desc@ or @\@export@ above it, one of them if there are several, as
    -- a definition keeps ('PmMatrixClause' @clauseDescs@, 'pickDesc'); its
    -- head, with any @\@nlg@ above it, and its @AKA@ come with the clause.
    clauseAnno cl b = maybe id setDesc (pickDesc cl.clauseDescs) (rangedAnno (clauseSpan cl b))

-- | @paths@ is the 'SectionPaths' the rules' defaults are named with
-- ('functionInputDefaults'): the module's own for its top-level rules, and
-- none for the rules of a @WHERE@ or @LET@.
withDecides :: SectionPaths -> [FunTypeSig] -> Check a -> Check a
withDecides paths rdecides =
  extendKnownGlobalMany topDecides . local \s -> s
    { functionTypeSigs = Map.fromList $ mapMaybe (\d -> (,d) <$> rangeOf d.anno) rdecides
    , mixfixRegistry = unionMixfixRegistry (buildMixfixRegistry rdecides) s.mixfixRegistry
    , visibleInputDefaults = Map.union (functionInputDefaults paths rdecides) s.visibleInputDefaults
    }
  where
    topDecides = fmap (.name) rdecides

-- | A rule's or record's own name behind the headings it is declared under, as
-- the owner of a default is named in the evaluator's @presumed@ report:
-- @Pricing.scaled@ for a @scaled@ in @§ Pricing@, and @A.B.scaled@ two sections
-- down. It is the spelling an ambiguity error gives the same declaration
-- ('sectionQualifiedWith'), so two declarations of one name under different
-- headings are told apart. Declared outside any heading, or already
-- qualified, the name is left as it is (card O6 of the overnight bench).
qualifiedOwner :: [Text] -> Name -> Name
qualifiedOwner heads n = case (rawName n, nonEmpty heads) of
  (NormalName t, Just qual) -> MkName (getAnno n) (QualifiedName qual t)
  _                         -> n

-- | The headings a declaration was registered under, innermost last, by its
-- 'Unique'. The same text 'sectionQualifiedWith' reads.
headingsOf :: SectionPaths -> Resolved -> [Text]
headingsOf paths r = NE.head <$> Map.findWithDefault [] (getUnique r) paths

-- | The heading a section is pushed onto the 'sectionStack' under
-- ('withSectionStack'): its own name, not its @AKA@ aliases.
headingText :: Name -> Text
headingText = rawNameToText . rawName

-- | The @TYPICALLY@ defaults of the rule inputs these signatures declare, for
-- the named applications that leave one out (W4). The default is the checked
-- one the signature already carries: 'checkTypicallyOpt' ran on it when the
-- signature was scanned, so it is a literal or a nullary constructor of the
-- declared type, and one rule's default cannot depend on another's.
--
-- Keyed by every name the rule is known by, because they share one 'Unique'
-- ('withQualified', the mixfix canonical alias).
--
-- Each default carries its rule's name behind the headings the rule is
-- declared under, read from @paths@ ('qualifiedOwner').
functionInputDefaults :: SectionPaths -> [FunTypeSig] -> InputDefaults
functionInputDefaults paths sigs = Map.fromList
  [ (getUnique r, defaults)
  | sig <- sigs
  , let MkTypeSig _ (MkGivenSig _ otns) _ = sig.rtysig
        MkAppForm _ ownerRef _ _ = sig.rappForm
        defaults = Map.fromList
          [ (getUnique n, MkInputDefault { owner = qualifiedOwner (headingsOf paths ownerRef) (getOriginal ownerRef), binder = getOriginal n, declaredAt = rangeOf d, value = d })
          | MkOptionallyTypedName _ n _ (Just d) <- otns
          ]
  , not (Map.null defaults)
  , not (isAssumed sig)
  , r <- sig.name.names
  ]
 where
  -- A written ASSUME is not a rule with a body: its inputs' TYPICALLY stays
  -- metadata until W6 (deferred, TYPICALLY-ONE-BEHAVIOUR-SPEC.md §4), and
  -- 'moduleInputDefaults', which carries a module's defaults to its importers,
  -- reads Decides only. Reading them here made the same named site check in
  -- the file that declares the ASSUME and fail across an IMPORT of it (review
  -- silent M3, 2026-10-03). Both now leave it as it was before W4.
  isAssumed sig = case sig.anno ^. annInfo of
    Just (TypeInfo _ (Just Assumed)) -> True
    _                                -> False

withExtraMixfix :: MixfixRegistry -> Check a -> Check a
withExtraMixfix mixfixAdds =
  local (updateMixfix mixfixAdds)
  where
    -- through the optic, not record syntax: 'mixfixRegistry' is a duplicated
    -- field name, so a record update here would be ambiguous under
    -- DuplicateRecordFields, and a positional match breaks whenever a field
    -- is added to 'CheckEnv'
    updateMixfix :: MixfixRegistry -> CheckEnv -> CheckEnv
    updateMixfix adds = over #mixfixRegistry (unionMixfixRegistry adds)

-- | Make the input defaults of a @WHERE@ or @LET@'s own rules visible to the
-- expression the bindings scope over, which is checked after the bindings'
-- own scope has closed ('withDecides' only holds for the bindings themselves).
withExtraInputDefaults :: InputDefaults -> Check a -> Check a
withExtraInputDefaults adds =
  local \ s -> s { visibleInputDefaults = Map.union adds s.visibleInputDefaults }

dedupCheckInfos :: [CheckInfo] -> [CheckInfo]
dedupCheckInfos = go Set.empty []
  where
    go _ acc [] = reverse acc
    go seen acc (ci:cis) =
      let ciNames = ci.names
          overlaps = any (`Set.member` seen) ciNames
          seen' = List.foldl' (flip Set.insert) seen ciNames
      in if overlaps
          then go seen acc cis
          else go seen' (ci:acc) cis

-- | Build the mixfix registry from a list of FunTypeSigs.
-- The registry maps from the first keyword of each mixfix function to the list
-- of FunTypeSigs that have that keyword, enabling efficient lookup at call sites.
buildMixfixRegistry :: [FunTypeSig] -> MixfixRegistry
buildMixfixRegistry sigs =
  let entries = mapMaybe toEntry sigs
      byCanon = Map.fromListWith (++) [(cn, [s]) | (cn, _fk, _kws, s) <- entries]
      byFirst = Map.fromListWith (++) [(fk, [cn]) | (cn, Just fk, _kws, _s) <- entries]
      kwSet   = Set.fromList [kw | (_cn, _fk, kws, _s) <- entries, kw <- kws]
  in MkMixfixRegistry byCanon byFirst kwSet
  where
    toEntry :: FunTypeSig -> Maybe (RawName, Maybe RawName, [RawName], FunTypeSig)
    toEntry sig = case sig.mixfixInfo of
      Nothing -> Nothing
      Just info ->
        Just ( canonicalMixfixName info
             , firstKeyword info
             , info.keywords
             , sig
             )

withDeclares :: [DeclChecked DeclareOrAssume] -> Check a -> Check a
withDeclares rdecls =
  let
    (rdeclares, rassumes) = partitionEithers (mapMaybe go rdecls)
    go :: DeclChecked DeclareOrAssume
          -> Maybe (Either (SrcRange, DeclChecked (Declare Resolved)) (SrcRange, DeclChecked (Assume Resolved)))
    go (MkDeclChecked (Left  a) cis) = Left  . (, MkDeclChecked a cis) <$> rangeOf a
    go (MkDeclChecked (Right a) cis) = Right . (, MkDeclChecked a cis) <$> rangeOf a
  in
    -- These are frame-local, by-'SrcRange' lookup maps: they are read only by
    -- 'lookupDeclareCheckedByAnno'/'lookupAssumeCheckedByAnno' to find the
    -- declaration being checked right now, which always lives in the current
    -- frame, so replacing (not accumulating) on scope entry is correct.
    -- Exhaustiveness checking's "every constructor in scope" query does NOT read
    -- these — it reads 'entityInfo' (see 'constructorsInScopeFromEntityInfo'),
    -- which is cumulative across scopes and imports and includes builtins.
    extendKnownGlobalMany topDeclares . local \s -> s
      { declareDeclarations = Map.fromList rdeclares
      , assumeDeclarations = Map.fromList rassumes
      }
    where
      topDeclares = foldMap (.publicNames) rdecls

withDeclareTypeSigs :: [DeclTypeSig] -> Check a -> Check a
withDeclareTypeSigs rdeclares =
  extendKnownGlobalMany topDeclares . local \s -> s
    { declTypeSigs = Map.fromList $ mapMaybe (\d -> (,d) <$> rangeOf d.anno) rdeclares
    }
  where
    topDeclares = fmap (.name) rdeclares

lookupFromCheckEnv :: (CheckEnv -> Map SrcRange a) -> Anno -> Check a
lookupFromCheckEnv sel ann = case rangeOf ann of
  Nothing ->
    fatalInternalError (MissingSrcRangeForDeclaration ann)
  Just r -> do
    topEnv <- asks sel
    case Map.lookup r topEnv of
      Nothing ->
        fatalInternalError (MissingDeclForSrcRange ann)
      Just x -> pure x

lookupFunTypeSigByAnno :: Anno -> Check FunTypeSig
lookupFunTypeSigByAnno = lookupFromCheckEnv (.functionTypeSigs)

lookupDeclTypeSigByAnno :: Anno -> Check DeclTypeSig
lookupDeclTypeSigByAnno = lookupFromCheckEnv (.declTypeSigs)

lookupDeclareCheckedByAnno :: Anno -> Check (DeclChecked (Declare Resolved))
lookupDeclareCheckedByAnno = lookupFromCheckEnv (.declareDeclarations)

lookupAssumeCheckedByAnno :: Anno -> Check (DeclChecked (Assume Resolved))
lookupAssumeCheckedByAnno = lookupFromCheckEnv (.assumeDeclarations)

-- | Combines environment and entityInfo into one single list
--
-- This is currently used to generate completions.
--
combineEnvironmentEntityInfo :: Environment -> EntityInfo -> Map RawName [CheckEntity]
combineEnvironmentEntityInfo env ei =
  Map.unionsWith catUnq $ foldMap (uncurry lookupUniques) $ Map.toList env
  where
  lookupUniques rn = mapMaybe \unique -> do
    (_, ce) <- ei Map.!? unique
    pure $ Map.singleton rn [ce]
  catUnq a b = nub $ a <> b -- if there are multiple of the same checkEntity, throw them out

-- | The 'OperatorInputs' of a module and of its imports: for each @+@ or @-@
-- that was read as the built-in one because nothing said what its operands
-- were, the inputs that stand as an operand of it and state no type; and the
-- inputs with no type that a rule passes, as they are, to one of those.
defaultedInputs :: Module Resolved -> [BuiltinChoice] -> OperatorInputs -> OperatorInputs
defaultedInputs program choices imported = passedOn (Map.union direct imported)
  where
    direct =
      Map.fromList
        [ (key, "the `" <> symbol <> "` in it was read as the one on numbers.")
        | c <- choices
        , c.decided
        , Just symbol <- [operator (rawName c.used)]
        , Just at <- [rangeOf =<< innermost c.at]
        , operand <- Map.findWithDefault [] at operands
        , (_, key) <- declaring operand
        ]
    -- follow the calls until no further input is found
    passedOn known
      | Map.null known || Map.size next == Map.size known = known
      | otherwise = passedOn next
      where
        next =
          Map.union known $ Map.fromList
            [ ( key
              , "it goes to " <> quotedName callee <> ", where the type was settled by reading an operator as the one on numbers."
              )
            | App _ f args <- exprs
            , (j, arg) <- zip [1 ..] args
            , Map.member (getUnique f, j) known
            , let callee = getActual f
            , operand <- bare arg
            , (_, key) <- declaring operand
            ]
    -- the rule inputs with no type that have this 'Unique', with their rule's
    -- name: the rule may enclose the one that uses it (a @WHERE@)
    declaring operand = Map.findWithDefault [] operand declarations
    declarations =
      Map.fromListWith (<>)
        [ (operand, [(name, (getUnique name, i))])
        | MkDecide _ (MkTypeSig _ (MkGivenSig _ headed) _) (MkAppForm _ name args _) body <- decides
          -- the inputs are written at the head of the rule, or, where it has none
          -- there, by the @GIVEN .. YIELD@ that is its body
        , let givens
                | null headed, null args = yielded body
                | otherwise = headed
        , (i, input) <- zip [1 ..] (if null args then map givenName givens else args)
        , let operand = getUnique input
        , and [ unwritten t | g@(MkOptionallyTypedName _ _ t _) <- givens, getUnique (givenName g) == operand ]
        ]
    -- the @GIVEN .. YIELD@ of a body, which a @WHERE@ can stand around
    yielded = \ case
      Lam _ (MkGivenSig _ givens) _ -> givens
      Where _ e _ -> yielded e
      LetIn _ _ e -> yielded e
      _ -> []
    decides = Optics.toListOf (gplate @(Decide Resolved) Optics.% Optics.cosmosOf (gplate @(Decide Resolved))) program
    exprs = Optics.toListOf (gplate @(Expr Resolved) Optics.% cosmosExpr) program
    -- the operands of every operator, by where it is written
    operands =
      Map.fromListWith (<>)
        [ (at, names)
        | e <- exprs
        , let names = operandsOf e
        , not (null names)
        , Just at <- [rangeOf e]
        ]
    givenName (MkOptionallyTypedName _ n _ _) = n
    -- no type, or the variable that 'inferLamGivens' gives an input with none
    unwritten = \ case
      Nothing -> True
      Just InfVar {} -> True
      _ -> False
    operator = \ case
      n | n == rawName plusName -> Just "+"
        | n == rawName minusName -> Just "-"
      _ -> Nothing
    -- the operator's own expression
    innermost = \ case
      WhileCheckingExpression e _ -> Just e
      WhileCheckingDecide _ up -> innermost up
      WhileCheckingDeclare _ up -> innermost up
      WhileCheckingAssume _ up -> innermost up
      WhileCheckingPattern _ up -> innermost up
      WhileCheckingType _ up -> innermost up
      None -> Nothing
    operandsOf = \ case
      Plus _ a b -> bare a <> bare b
      Minus _ a b -> bare a <> bare b
      App _ _ [a, b] -> bare a <> bare b
      _ -> []
    bare = \ case
      Var _ n -> [getUnique n]
      App _ n [] -> [getUnique n]
      _ -> []

-- | Turn a mismatch at a use of one of the 'OperatorInputs' into the one that
-- names the operator.
noteDefaultedInput :: EntityInfo -> OperatorInputs -> CheckErrorWithContext -> CheckErrorWithContext
noteDefaultedInput entities inputs err@(MkCheckErrorWithContext kind ctx) = case kind of
  TypeMismatch ec@(ExpectAppArgContext False rule i) expected given
    | Just op <- Map.lookup (getUnique rule, i) inputs -> noted op rule ec expected given
  TypeMismatch ec@(ExpectNamedArgContext rule input) expected given
    | Just (_, KnownTerm ty _) <- Map.lookup (getUnique rule) entities
    , Just i <- List.elemIndex (Just (rawName (getActual input))) (inputNames ty)
    , Just op <- Map.lookup (getUnique rule, i + 1) inputs -> noted op rule ec expected given
  _ -> err
  where
    noted op rule ec expected given =
      MkCheckErrorWithContext (DefaultedInputMismatch op rule ec expected given) ctx
    inputNames = \ case
      Forall _ _ t -> inputNames t
      Fun _ params _ -> [ rawName . getActual <$> n | MkOptionallyNamedType _ n _ <- params ]
      _ -> []

-- | Can be used to apply the final substitution after type-checking, expanding
-- inference variables whenever possible.
--
applyFinalSubstitution :: ApplySubst a => Substitution -> NormalizedUri -> a -> a
applyFinalSubstitution subst moduleUri t =
  let
    cs = mkInitialCheckState subst
    ce = mkInitialCheckEnv moduleUri Map.empty Map.empty
  in
    case runCheckUnique (applySubst t) ce cs of
      (w, _cs') ->
        let
          (_errs, r) = runWith w
        in
          r

-- | Helper function to run the check monad and expect a unique result.
--
-- INVARIANT (callers must guarantee determinism): every alternative-producing
-- path under 'checkProgram' must be collapsed by 'prune' (or 'softprune')
-- before results merge into the module traversal. At the time of writing, the
-- forking consumers are all pruned: the scan phases prune per declaration
-- ('scanTyDeclDeclare', 'inferTyDeclDeclare', 'scanFunSigDecide'),
-- 'inferTopDecl' prunes Declare/Decide/Assume/Timezone, and 'inferDirective'
-- prunes LazyEval/LazyEvalTrace/Check/Contract/Assert/AssertRefused; Import/Section name
-- handling is deterministic ('def'/'ref'). The other two callers of this
-- function only run 'applySubst', which never forks.
--
-- If you add a directive or top-level declaration case that runs
-- 'checkExpr'/'inferExpr', wrap it in 'prune', or the 'error' below becomes
-- reachable from ordinary user input (this happened for #ASSERT and
-- TIMEZONE IS; see specs/as-built/tc-soundness.md). We deliberately keep these arms as 'error'
-- rather than auto-recovering: now that those are pruned, reaching them
-- requires a compiler bug (a missing 'prune'), and failing loudly in
-- CI/golden runs beats silently
-- committing to an arbitrary typing. The CLI/LSP drivers have catch-alls
-- that keep interactive sessions alive.
runCheckUnique :: Check a -> CheckEnv -> CheckState  -> (With CheckErrorWithContext a, CheckState)
runCheckUnique c e s =
  case runCheck c e s of
    [] -> error "internal error: expected unique result, got none"
    [(w, s')] -> (w, s')
    _ -> error "internal error: expected unique result, got several"

-- | Run a sub-computation for its VALUE only: select one viable candidate
-- (the first one free of 'SError'-severity diagnostics, the way 'prune'
-- would), DISCARD every diagnostic it emitted along the way, and return
-- 'Nothing' when no candidate is viable.
--
-- The caller's 'CheckState' is restored except for the unique 'supply',
-- which advances to the chosen candidate's — fresh uniques minted inside
-- (by 'def' \/ 'newUnique') may survive in the returned value and must not
-- be re-minted. Everything else (substitution, 'infoMap' \/ 'nlgMap' \/
-- 'scopeMap' \/ 'descMap' insertions) is dropped: 'checkClauseMatrix' uses
-- this to RE-check patterns that were already checked inside the desugared
-- tree, and re-emitting their diagnostics or map entries would duplicate
-- every one of them.
quietly :: Check a -> Check (Maybe a)
quietly m = MkCheck $ \ _ e s ->
  let candidates = runCheck (fullSearch m) e s
  in case filter (viableCandidate . fst) candidates of
       ((w, s') : _) ->
         let (_discardedDiags, a) = runWith w
         in [(Plain (Just a), s { supply = s'.supply })]
       [] -> [(Plain Nothing, s)]

-- ------------------------------------
-- Check Primitives
-- ------------------------------------

instantiate :: Type' Resolved -> Check (Type' Resolved)
instantiate (Forall _ann ns t) = do
  substitution <- Map.fromList <$> traverse (\ n -> let (u, o) = getUniqueName n; r = rawName o in fresh r >>= \ v -> pure (u, v)) ns
  pure (substituteType substitution t)
instantiate t             = pure t

-- | Make a type application from a type variable. Also change defining
-- occurrences into references.
--
-- This is because this function is used to build the types of constructors
-- and selectors, where we build a type from the original type declaration
-- which has defining occurrences of the type variables.
--
tyvar :: Resolved -> Type' Resolved
tyvar (Def u n) = TyApp emptyAnno (Ref n u n) []
tyvar r         = TyApp emptyAnno r           []

checkBinOp ::
     Type' Resolved
  -> Type' Resolved
  -> Type' Resolved
  -> Text
  -> (Anno -> Expr Resolved -> Expr Resolved -> Expr Resolved)
  -> Anno
  -> Expr Name
  -> Expr Name
  -> Check (Expr Resolved, Type' Resolved)
checkBinOp t1 t2 tr opname op ann e1 e2 = do
  e1' <- checkExpr (ExpectBinOpArgContext opname 1) e1 t1
  e2' <- checkExpr (ExpectBinOpArgContext opname 2) e2 t2
  pure (op ann e1' e2', tr)

-- | A regulative @RAND@\/@ROR@ whose @DEONTIC party action@ type is given:
-- both operands are checked against it, left first, with the inert context
-- set for each. Shared by the two paths — 'inferExpr' gives a fresh contract
-- type, 'checkRegulativeBinOp' the expected one after unifying with it.
regulativeBinOpAt ::
     Type' Resolved
  -> Text
  -> (Anno -> Expr Resolved -> Expr Resolved -> Expr Resolved)
  -> InertContext
  -> Anno
  -> Expr Name
  -> Expr Name
  -> Check (Expr Resolved, Type' Resolved)
regulativeBinOpAt contractT opname op ctx ann e1 e2 =
  checkBinOp contractT contractT contractT opname op ann
    (setInertContext ctx e1) (setInertContext ctx e2)

-- | A regulative @RAND@\/@ROR@ checked against an expected type: unify the
-- expected type with a @DEONTIC party action@ FIRST, then check both operands
-- at it, so a @BREACH BY <list>@ in either operand is read against the
-- rule's party type (see the 'checkExpr' clauses that call this, and
-- 'checkBreachParty').
checkRegulativeBinOp ::
     ExpectationContext
  -> Text
  -> (Anno -> Expr Resolved -> Expr Resolved -> Expr Resolved)
  -> InertContext
  -> Anno
  -> Expr Name
  -> Expr Name
  -> Type' Resolved
  -> Check (Expr Resolved)
checkRegulativeBinOp ec opname op ctx ann e1 e2 t = do
  partyT <- fresh (NormalName "party")
  actT <- fresh (NormalName "action")
  let contractT = contract partyT actT
  expect ec t contractT
  fst <$> regulativeBinOpAt contractT opname op ctx ann e1 e2

-- Phase 4. The fields' @TYPICALLY@ defaults were checked, with the rest of the
-- module's, before the first body ('withCheckedFieldDefaults').
inferDeclare :: Declare Name -> Check (Declare Resolved, [CheckInfo])
inferDeclare (MkDeclare ann _tysig appForm _t) =
  errorContext (WhileCheckingDeclare (getName appForm)) do
    d <- lookupDeclareCheckedByAnno ann
    pure (d.payload, d.publicNames)

-- | Check the @TYPICALLY@ default of every record field in the module, once,
-- before any body is checked, and keep the results where a construction can
-- read them (W5).
--
-- A construction that leaves a defaulted field out takes the field's checked
-- default ('supplyAppNamed'), so the default has to be there when a body BEFORE
-- the @DECLARE@ in the file is checked, which in-order checking at the
-- declaration would not give. That is the same reason a field's default is
-- checked in phase 4 and not phase 1 ('checkFieldDefaults'): here every
-- constructor is in scope.
--
-- Errors are reported here, under the record's own context, exactly as
-- 'inferDeclare' did; 'inferDeclare' now only reads the result.
withCheckedFieldDefaults :: Module Name -> Check a -> Check a
withCheckedFieldDefaults m act = do
  checked <- for (declaresOf m) \ (heads, MkDeclare ann _ appForm t) -> do
    dc <- lookupDeclareCheckedByAnno ann
    payload <-
      prune $ errorContext (WhileCheckingDeclare (getName appForm)) $
        checkFieldDefaults t dc.payload
    pure (heads, ann, MkDeclChecked payload dc.publicNames)
  local
    (\ s -> s
      { declareDeclarations =
          Map.union
            (Map.fromList [ (r, dc) | (_, ann, dc) <- checked, Just r <- [rangeOf ann] ])
            s.declareDeclarations
      , visibleInputDefaults =
          Map.union (foldMap (\ (heads, _, dc) -> recordInputDefaults heads dc.payload) checked) s.visibleInputDefaults
      })
    act
 where
  -- Each record with the headings it is declared under. A record constructor
  -- is deliberately not recorded in 'sectionPaths' ('addQualifiedAliases'), so
  -- the headings are carried down the sections here.
  declaresOf (MkModule _ _ sect) = fromSection [] sect
  fromSection heads (MkSection _ mname _ _ decls) =
    concatMap (fromDecl (heads <> foldMap (pure . headingText) mname)) decls
  fromDecl heads = \ case
    Declare _ d -> [(heads, d)]
    Section _ s -> fromSection heads s
    _           -> []

-- | The @TYPICALLY@ defaults a checked module declares, for the modules that
-- import it ('CheckResult.inputDefaults'): those of its rules' inputs, found on
-- each rule's own signature, and those of its records' fields.
--
-- The recorded type of each default is dropped. It was inferred in THIS
-- module's substitution, and an importer would otherwise be handed inference
-- variables it has no substitution for (see 'unionImportedCheckEnv', which
-- takes only zonked input). Nothing reads a default's type: it is the declared
-- type of the input, and the application that takes it is checked against that.
moduleInputDefaults :: Module Resolved -> InputDefaults
moduleInputDefaults (MkModule _ _ sect) = Map.map (Map.map untyped) (fromSection [] sect)
 where
  -- The headings are carried down the sections, as in 'withCheckedFieldDefaults'.
  fromSection heads (MkSection _ mname _ _ decls) =
    Map.unions (map (fromDecl (heads <> foldMap (pure . headingText . getOriginal) mname)) decls)
  fromDecl heads = \ case
    Decide _ (MkDecide _ (MkTypeSig _ (MkGivenSig _ otns) _) (MkAppForm _ n _ _) _)
      | not (Map.null ds) -> Map.singleton (getUnique n) ds
      where
        ds = Map.fromList
          [ (getUnique bn, MkInputDefault { owner = qualifiedOwner heads (getOriginal n), binder = getOriginal bn, declaredAt = rangeOf d, value = d })
          | MkOptionallyTypedName _ bn _ (Just d) <- otns
          ]
    Declare _ d -> recordInputDefaults heads d
    Section _ s -> fromSection heads s
    _           -> Map.empty
  untyped d =
    MkInputDefault
      { owner = d.owner
      , binder = d.binder
      , declaredAt = d.declaredAt
      , value = d.value & annoOf %~ \ a -> a { extra = a.extra { resolvedInfo = Nothing } }
      }

-- | The defaults of a record's fields, and of the payload fields of an enum
-- constructor that carries data, keyed by the constructor.
--
-- The payload of an enum constructor takes a @TYPICALLY@ exactly as a record
-- field does, so a construction that leaves one out takes its default (Lane C
-- L7, ruled 2026-10-12, option B: our treatment of plain records, the products,
-- carries across to the records inside enums, the sums of products). Until then
-- only a record was offered and omitting a payload field stayed an error.
--
-- Every record constructor has an entry, and so has every enum constructor that
-- carries data, EMPTY when no field declares a default. That is how @T WITHAL@
-- ('inferWithal') tells a constructor with fields from a nullary one and from a
-- rule with no defaulted input; 'supplyAppNamed' reads a missing entry and an
-- empty one the same way. A nullary constructor has no entry: it has no fields
-- to take defaults for.
recordInputDefaults :: [Text] -> Declare Resolved -> InputDefaults
recordInputDefaults heads = \ case
  MkDeclare _ _ _ (RecordDecl _ (Just con) tns) ->
    Map.singleton (getUnique con) ds
    where
      ds = Map.fromList
        [ (getUnique fn, MkInputDefault { owner = qualifiedOwner heads (getOriginal con), binder = getOriginal fn, declaredAt = rangeOf d, value = d })
        | MkTypedName _ fn _ (Just d) _ <- tns
        ]
  MkDeclare _ _ _ (EnumDecl _ cds) ->
    Map.fromList
      [ (getUnique con, ds)
      | MkConDecl _ con tns <- cds
      , not (null tns)
      , let ds = Map.fromList
              [ (getUnique fn, MkInputDefault { owner = qualifiedOwner heads (getOriginal con), binder = getOriginal fn, declaredAt = rangeOf d, value = d })
              | MkTypedName _ fn _ (Just d) _ <- tns
              ]
      ]
  _ -> Map.empty

-- | Check each field's @TYPICALLY@ default, now that every constructor is in
-- scope.
--
-- Phase 1 ('inferTyDeclDeclare') checks a DECLARE while only the type NAMES
-- are known, so a field default naming an enum constructor could not resolve
-- there: @colour IS A Colour TYPICALLY Red@ failed with "I could not find a
-- definition for the identifier Red", and then, the reference being
-- unresolved, with the misleading "must be a literal" (p10 of
-- TYPICALLY-ONE-BEHAVIOUR-SPEC.md, L4 there). The same default on a @GIVEN@
-- checked fine. 'inferSelector' therefore leaves a field's default unchecked,
-- and it is checked here, against the field type phase 1 resolved.
checkFieldDefaults :: TypeDecl Name -> Declare Resolved -> Check (Declare Resolved)
checkFieldDefaults t (MkDeclare dann dsig daf rt) =
  MkDeclare dann dsig daf <$> case (t, rt) of
    (RecordDecl _ _ tns, RecordDecl rann mcon rtns) ->
      RecordDecl rann mcon <$> fields TypicallyOnRecordField recordName tns rtns
    (EnumDecl _ cds, EnumDecl rann rcds) ->
      EnumDecl rann <$> zipWithM conFields cds rcds
    _ -> pure rt
 where
  recordName = case daf of MkAppForm _ rn _ _ -> Just (getName rn)
  conFields (MkConDecl _ _ tns) (MkConDecl cann cn rtns) =
    MkConDecl cann cn <$> fields TypicallyOnPayloadField (Just (getName cn)) tns rtns
  -- Each field's @TYPICALLY@ is reported where it is checked, once, with the
  -- annotation it was written in.
  fields site owner = zipWithM \ (MkTypedName fieldAnn n _ mTypically _) (MkTypedName fann fn fty _ fmeans) -> do
    rTypically <- checkTypicallyIn True n fty mTypically
    reportTypicallyRemoved site owner fieldAnn n mTypically
    pure (MkTypedName fann fn fty rTypically fmeans)

-- | Where an 'Assume' node came from. Only an author-written @ASSUME@ is the
-- deprecated spelling; the 0-ary @ASSUME@ that 'desugarSectionGivens' prepends
-- for each section-@GIVEN@ parameter is the checker's own elaboration of the
-- ruled spelling, and must not be warned about. 'inferSection' tells the two
-- apart with 'isSectionBinderElaboration', the same name-based test every
-- other consumer of the elaborations uses.
data AssumeOrigin
  = WrittenAssume
    -- ^ Author-written, at the top level of a section.
  | WrittenLocalAssume
    -- ^ Author-written, inside a @WHERE@: no section to move it to.
  | SectionGivenElaboration

-- | We allow assumptions for types, but we could potentially be more
-- sophisticated here.
--
-- In particular, we currently treat assumed types as enumeration types with no known
-- constructors (empty types). The dedicated spelling for that is now a bodiless
-- @DECLARE T@ ('OpaqueDecl'), which 'inferTypeName' gives the very same entity;
-- @ASSUME T IS A TYPE@ is its deprecated synonym (IMPLICIT-PROPS-DESIGN.md §11.1).
--
-- TODO: I think the checking whether we have a type declaration or a term
-- declaration is off, because we can have a type declaration of the form
--
-- @
-- GIVETH A TYPE
-- ASSUME T
-- @
--
-- which would currently not match the first case.
--
inferAssume :: AssumeOrigin -> Assume Name -> Check (Assume Resolved, [CheckInfo])
inferAssume origin (MkAssume ann _tysig appForm (Just (Type _tann)) _mTypically) = do
  -- declaration of a type
  errorContext (WhileCheckingAssume (getName appForm)) do
    d <- lookupAssumeCheckedByAnno ann
    let MkAssume _ _ rappForm _ _ = d.payload
    warnDeprecatedAssume origin ann (getName appForm) AssumeTypeRole
      (Just ("DECLARE " <> prettyLayout rappForm)) [] False
    pure (d.payload, d.publicNames)
inferAssume origin (MkAssume ann _tysig appForm mt mTypically) = do
  -- declaration of a term
  dHead <- lookupFunTypeSigByAnno ann
  -- The signature scan restructures a mixfix or infix head to its keyword
  -- (@a `plus` b@ becomes head @plus@, inputs @a b@), so the checked
  -- 'rappForm' is what names the declaration. The source 'appForm' still
  -- starts with whatever token the author wrote first — for an infix pattern
  -- that is the first input, which is not a name of anything.
  let headName = getName dHead.rappForm
  errorContext (WhileCheckingAssume headName) do
        -- check that the given result type matches the result type in the type signature
        extendKnownMany dHead.arguments do
          rmt <- case mt of
            Nothing -> pure Nothing
            Just t  -> do
              rt' <- inferType t
              expect (ExpectAssumeSignatureContext (rangeOf dHead.resultType)) dHead.resultType rt'
              pure (Just rt')

          rTypically <- checkTypically (getName appForm) dHead.resultType mTypically

          -- The deprecation warning reads the declared type off @rmt@ where
          -- there is one: for a bare @ASSUME age IS A NUMBER@ the scanned
          -- signature's result is still a fresh inference variable
          -- ('scanFunSigAssume' merges the @IS A@ type into the signature
          -- only when a GIVEN is present), and only the 'expect' above ties
          -- the two together.
          let declaredType = fromMaybe dHead.resultType rmt
              role = assumeRoleOf dHead declaredType
          let replacementLine = assumeReplacementLine dHead declaredType role
          warnDeprecatedAssume origin ann headName role
            replacementLine
            (assumeAliases dHead.rappForm)
            (isJust mTypically)
          -- An author-written ASSUME's TYPICALLY. A section GIVEN's is reported
          -- from the section, where its keyword is.
          case origin of
            SectionGivenElaboration -> pure ()
            _ -> reportTypicallyRemoved TypicallyOnAssume Nothing ann headName mTypically

          -- See Note [Adding type information to all binders]
          assume <-
            MkAssume dHead.anno
              <$> traverse resolvedType dHead.rtysig
              <*> traverse resolvedType dHead.rappForm
              <*> pure rmt
              <*> pure rTypically
              >>= nlgAssume
          pure (assume, [dHead.name])

-- | The deprecation warning for an author-written @ASSUME@ ('DeprecatedAssume');
-- nothing for the checker's own section-@GIVEN@ elaborations.
warnDeprecatedAssume :: AssumeOrigin -> Anno -> Name -> AssumeRole -> Maybe Text -> [Name] -> Bool -> Check ()
warnDeprecatedAssume SectionGivenElaboration _ _ _ _ _ _ = pure ()
warnDeprecatedAssume origin ann n role mReplacement aliases hasTypically =
  addWarning $ DeprecatedAssume MkDeprecatedAssumeInfo
    { name = n
    , role
    , place = case origin of
        WrittenLocalAssume -> InWhere
        _                  -> AtTopLevel
    , replacement = mReplacement
    , aliases
    , annotated = isJust ann.extra.desc || isJust (view annRef ann)
    , hasTypically
    }

-- | The error for one @TYPICALLY \<default\>@ clause ('TypicallyRemoved'), drawn
-- where the clause is written: one error for each clause, none for a node with
-- no default. It changes nothing else about the check: the default is still
-- checked and kept as before, so that nothing after it is hidden, and so that
-- the source a tool writes around an author's file (the wrapper of a request,
-- which the type-check rule filters these errors out of) still checks.
--
-- A section @GIVEN@'s clause is reported from the section ('inferSection'),
-- where its concrete syntax is: the @ASSUME@ the checker elaborates it into is
-- token-free, and has no keyword to anchor the error on.
reportTypicallyRemoved :: TypicallySite -> Maybe Name -> Anno -> Name -> Maybe (Expr Name) -> Check ()
reportTypicallyRemoved _ _ _ _ Nothing = pure ()
reportTypicallyRemoved site owner0 ann n (Just d) = do
  -- An input of a rule is named after the rule: the nearest definition being
  -- checked, which is where the input is written.
  ctx <- asks (.errorContext)
  -- The owner of a mixfix rule's input is read off its head as written, which
  -- starts with the input itself; an owner that is the input's own name says
  -- nothing, and is left out.
  let notItself o = if rawNameToText (rawName o) == rawNameToText (rawName n) then Nothing else Just o
      owner = case site of
        TypicallyOnInput -> (owner0 <|> enclosingDefinition ctx) >>= notItself
        _                -> owner0
  addError $ TypicallyRemoved MkTypicallyRemovedInfo
    { range = typicallyClauseRange ann d
    , name = n
    , owner
    , site
    , value = prettyLayout d
    }

-- | The definition a check is inside of, innermost first.
enclosingDefinition :: CheckErrorContext -> Maybe Name
enclosingDefinition = \ case
  WhileCheckingDecide n _       -> Just n
  WhileCheckingDeclare _ c      -> enclosingDefinition c
  WhileCheckingAssume _ c       -> enclosingDefinition c
  WhileCheckingExpression _ c   -> enclosingDefinition c
  WhileCheckingPattern _ c      -> enclosingDefinition c
  WhileCheckingType _ c         -> enclosingDefinition c
  None                          -> Nothing

-- | The @TYPICALLY \<default\>@ text: from the keyword to the end of the
-- default. The keyword is read back off the node's concrete syntax, as
-- 'Syntax.exactlyKeywordRange' reads @EXACTLY@; a node with no such token (one
-- the checker built) gives the default's own range.
typicallyClauseRange :: Anno -> Expr Name -> Maybe SrcRange
typicallyClauseRange ann d = case (typicallyKeywordRange ann, rangeOf d) of
  (Just kw, Just dr)
    | kw.moduleUri == dr.moduleUri ->
        -- the hull of the two, as 'hullRange' makes one of clause heads
        Just MkSrcRange { start = kw.start, end = dr.end, length = kw.length + dr.length, moduleUri = kw.moduleUri }
  (_, dr) -> dr

-- | The range of the @TYPICALLY@ keyword in a node's own annotation, if the
-- node was written with one.
typicallyKeywordRange :: Anno -> Maybe SrcRange
typicallyKeywordRange ann =
  listToMaybe
    [ t.range
    | AnnoCsn _ cluster <- ann.payload
    , t <- allClusterTokens cluster
    , t.payload == Lexer.TKeywords Lexer.TKTypically
    ]

-- | R3: the deprecation warning for an @EXACTLY@ written in a regulative
-- action pattern. Fires only inside an action ('CheckEnv.actionPatternPos'),
-- because R6 was decided DEONTIC-ONLY and @EXACTLY@ is still the only way to
-- pin a value in a @CONSIDER … WHEN@.
--
-- The keyword is read back off the concrete syntax rather than off the AST:
-- R2 admits a bare parenthesised expression in pattern position, and that
-- produces the very same 'PatExpr'. 'L4.Parser.patExpr' is the only production
-- that puts a 'TKExact' into a pattern's own annotation.
--
-- The five forms that say the keyword cannot be dropped are given here, before
-- the check of what is pinned, which this takes as its last argument: they say
-- nothing about whether the file checks, and stand beside the error of an
-- operand that does not check, as the advice for it. The form that says to drop
-- the keyword is 'warnDropExactly', given after the pattern has been checked.
warnDeprecatedExactly :: Anno -> Expr Name -> Check a -> Check a
warnDeprecatedExactly ann expr pinned = do
  advice <- exactlyAdvice ann expr
  case advice of
    Just (kwRange, a@(KeepItUnresolved)) -> emitDeprecatedExactly kwRange a *> pinned
    Just (kwRange, a@(KeepItShadowedByConstructor _)) -> emitDeprecatedExactly kwRange a *> pinned
    Just (kwRange, a@(KeepItBracketReadAsPattern _)) -> emitDeprecatedExactly kwRange a *> pinned
    Just (kwRange, a@(KeepItField _)) -> emitDeprecatedExactly kwRange a *> pinned
    Just (kwRange, a@(KeepItFollowedByInCall _)) -> emitDeprecatedExactly kwRange a *> pinned
    _ -> pinned

-- | The form of the warning that says to drop the keyword, for every @EXACTLY@
-- in an action pattern, an element of a @FOLLOWED BY@ or an argument of a
-- constructor included. It also says that nothing is broken and that the rule
-- means what it meant, so it follows the check of the whole action pattern, the
-- action type it is checked against included, and is given only when that check
-- found no error: not beside an operand that is ambiguous, a function that
-- cannot be compared, or a value that does not fit its slot, wherever in the
-- pattern the error is. Each element is read where the checker read it, at an
-- argument position, which decides how a selector-spelled name reads.
warnDropExactly :: Pattern Name -> Check ()
warnDropExactly = \ case
  PatExpr ann expr -> do
    advice <- exactlyAdvice ann expr
    case advice of
      Just (kwRange, a@(DropTheKeyword _)) -> emitDeprecatedExactly kwRange a
      _                                    -> pure ()
  PatCons _ p1 p2 -> descendActionPattern (warnDropExactly p1 *> warnDropExactly p2)
  PatApp _ _ ps   -> descendActionPattern (traverse_ warnDropExactly ps)
  _               -> pure ()

-- | The range of an @EXACTLY@ written in an action, and what to write instead.
exactlyAdvice :: Anno -> Expr Name -> Check (Maybe (SrcRange, ExactlyAdvice))
exactlyAdvice ann expr = do
  inAction <- inActionPattern
  case guard inAction *> exactlyKeywordRange ann of
    Nothing      -> pure Nothing
    Just kwRange -> do
      advice <- exactlyReplacement expr
      pure (Just (kwRange, advice))

emitDeprecatedExactly :: SrcRange -> ExactlyAdvice -> Check ()
emitDeprecatedExactly kwRange advice =
  addWarning $ DeprecatedExactly MkDeprecatedExactlyInfo
    { range = Just kwRange
    , advice
    }

-- | What to write instead of @EXACTLY \<operand\>@. A bare name loses the
-- keyword and nothing else (R1 makes the name refer); anything else keeps its
-- parentheses (R2 admits a parenthesised expression in pattern position).
--
-- The advice is given only where the text, written in place of the keyword, is
-- read as the same expression and so gives the same verdicts. Four operand
-- classes cannot take it:
--
--   * a bare name that resolves to nothing in scope, or only to a field
--     selector, would become a fresh WILDCARD rather than a reference
--     ('KeepItUnresolved');
--   * a bare name that names a data constructor /as well as/ a value would
--     become the CONSTRUCTOR pattern, while @EXACTLY@ evaluates it as the value
--     ('KeepItShadowedByConstructor');
--   * a bracket in which a name that R1 does not read as a reference stands
--     where the bracket without the keyword is read as a pattern for that
--     name, and not as an expression: a constructor with a rule's word after
--     it, a name that is a constructor and a value, a field selector, or a name
--     that names nothing in scope, as the first name of the bracket or in the
--     arguments of the constructors that lead from it, at any depth, and
--     in either element of a @FOLLOWED BY@ ('KeepItBracketReadAsPattern', and
--     'KeepItField' for a field selector);
--   * a bracket that starts with a name that refers to something and has an
--     argument that holds a @FOLLOWED BY@, whether it is that name applied to
--     the argument or a call of a rule with words of its own that has it for an
--     argument, which 'patternAsExpr' cannot make an expression of
--     ('KeepItFollowedByInCall').
--     See 'bracketReadAsPattern'.
--
-- For the third class the warning says what to write instead: for a field, the
-- genitive, which a bracket without the keyword reads as an expression, and
-- otherwise a name for the value in a @WHERE@. It does not advise the @OF@ form:
-- the form that reads back is the rule's canonical name with @OF@, as in
-- @_ mixed with blue OF Red@, which this warning cannot write without the
-- checked rule.
--
-- Everything else gives the same verdicts. A literal is already a literal in
-- pattern position, a constructor alone is already a constructor pattern, and a
-- reference is what @EXACTLY@ meant in the first place. A compound operand keeps
-- its parentheses. When it starts with a name that refers to something, and
-- no argument of that name holds a @FOLLOWED BY@, it stays an expression. When
-- it starts with a constructor it is the constructor pattern of the same value,
-- provided its arguments are read as they are in the expression, and so is a
-- @FOLLOWED BY@ whose elements are.
--
-- R3 as drafted claimed the drop was unconditionally safe, on the reasoning
-- that an operand resolving to nothing is already an error today. It is, but
-- the error is the one R1 would REPLACE with a silent wildcard, which is the
-- defect the whole rule exists to remove. The constructor case is the same
-- kind of trap: a warning that advised dropping the keyword would flip which
-- colour discharges an obligation. On @main@ an expression that names both a
-- constructor and a value of the same type is reported as ambiguous, so this
-- advice accompanies that error rather than a clean check.
exactlyReplacement :: Expr Name -> Check ExactlyAdvice
exactlyReplacement = \ case
  Var _ n    -> nameReplacement n
  App _ n [] -> nameReplacement n
  Lit _ l    -> pure (DropTheKeyword (prettyLayout l))
  e          -> do
    kept <- bracketReadAsPattern e
    pure (fromMaybe (DropTheKeyword ("(" <> prettyLayout e <> ")")) kept)
  where
    nameReplacement n = actionNameReading n >>= \ case
      ReadsAsBinder                   -> pure KeepItUnresolved
      ReadsAsConstructorShadowingTerm -> pure (KeepItShadowedByConstructor n)
      _                               -> pure (DropTheKeyword (prettyLayout n))

-- | Is this operand, in brackets and without its @EXACTLY@, read as a pattern
-- that means something else, or nothing? If so, the advice that says why.
--
-- An operand that is a name followed by items, an application with @OF@ or a
-- phrase, is read by the pattern parser as a pattern ('L4.Parser.patApp') when
-- it can read the items, and then 'inferPatternAt' reads the application by its
-- head: as an expression when 'actionNameReading' says the head refers to
-- something and 'patternAsExpr' can make an expression of its items, and
-- otherwise as a constructor pattern ('inferPatternApp'). A bracket whose items
-- the pattern parser cannot read, such as one with a genitive in it, is read as
-- an expression whatever its head is, so the advice is withheld there more
-- often than it need be, which is safe.
--
-- A head that refers to something is read as an expression, but 'patternAsExpr'
-- has no expression for a pattern @FOLLOWED BY@ (@PatCons@), so a @FOLLOWED BY@
-- anywhere in its items, through the applications that the pattern grammar
-- reads, sends the bracket to 'inferPatternApp', which refuses the head as a
-- constructor that is not there. This holds whether the head is applied to the
-- items or a word of a rule among them makes a call of the rule that has them
-- for arguments, so the test does not ask which it is.
--
-- A constructor head makes the same value that the expression makes when the
-- items are its arguments and each is read as in the expression. A rule's word
-- among the items makes a call of the rule in the expression ('phraseOutcome'),
-- and in the pattern an argument that the constructor does not take. The
-- arguments of a constructor are read as patterns in turn, so each is judged
-- the same way, at any depth: a bare name is read by 'actionNameReading'
-- ('ReadsAsBinder' and 'ReadsAsConstructorShadowingTerm' are not an
-- expression's reading of it), and a bracket is judged by its own head. A
-- @FOLLOWED BY@ is read as a pattern too, its head and its tail as patterns in
-- an argument position, and each is judged in the same way.
--
-- The text advised is the operand as 'prettyLayout' prints it, and a name in
-- brackets at the start of a phrase is printed without them, so the name is
-- judged as the head the printed text has. That is a second reason, with the
-- genitive, why the keyword is sometimes kept where deleting only the keyword
-- would have worked.
bracketReadAsPattern :: Expr Name -> Check (Maybe ExactlyAdvice)
bracketReadAsPattern = judge
  where
    judge :: Expr Name -> Check (Maybe ExactlyAdvice)
    judge = \ case
      App _ h args@(_ : _) -> byHead h False args
      Phrase ann items@(firstItem : rest)
        | Just h <- printedHead firstItem -> do
            env <- ask
            byHead h (not (appliesHead env ann items h)) rest
      Cons _ a b -> descendActionPattern (firstAdvice [a, b])
      _ -> pure Nothing

    printedHead :: Expr Name -> Maybe Name
    printedHead = \ case
      App _ m [] -> Just m
      _          -> Nothing

    -- The advice for an application of a name to items; the items are read as
    -- the arguments of the name when it is a constructor.
    byHead :: Name -> Bool -> [Expr Name] -> Check (Maybe ExactlyAdvice)
    byHead h otherReading args = actionNameReading h >>= \ case
      ReadsAsLexicalReference         -> refers h args
      ReadsAsOuterReference           -> refers h args
      ReadsAsConstructor
        | otherReading                -> keep h
        | otherwise                   -> descendActionPattern (firstAdvice args)
      ReadsAsConstructorShadowingTerm -> keep h
      ReadsAsBinder                   -> keepBinder h

    -- A name that refers to something is read as an expression, with its items,
    -- unless a @FOLLOWED BY@ is among them; whether the name is applied to them
    -- or starts a call of a rule makes no difference.
    refers :: Name -> [Expr Name] -> Check (Maybe ExactlyAdvice)
    refers h args
      | any holdsFollowedBy args = pure (Just (KeepItFollowedByInCall h))
      | otherwise                = pure Nothing

    -- Does the item hold a @FOLLOWED BY@, through the applications that the
    -- pattern grammar reads as applications? An item of any other form is an
    -- expression, which can hold one.
    holdsFollowedBy :: Expr Name -> Bool
    holdsFollowedBy = \ case
      Cons {}        -> True
      App _ _ args   -> any holdsFollowedBy args
      Phrase _ items -> any holdsFollowedBy items
      _              -> False

    -- The first advice that any argument of a constructor draws.
    firstAdvice :: [Expr Name] -> Check (Maybe ExactlyAdvice)
    firstAdvice = \ case
      []     -> pure Nothing
      a : as -> argument a >>= maybe (firstAdvice as) (pure . Just)

    argument :: Expr Name -> Check (Maybe ExactlyAdvice)
    argument = \ case
      App _ n [] -> actionNameReading n >>= \ case
        ReadsAsBinder                   -> keepBinder n
        ReadsAsConstructorShadowingTerm -> keep n
        _                               -> pure Nothing
      a -> judge a

    keep :: Name -> Check (Maybe ExactlyAdvice)
    keep = pure . Just . KeepItBracketReadAsPattern

    -- 'ReadsAsBinder' is a field selector or a name that names nothing. A field
    -- has a form that needs no keyword, so it gets advice of its own.
    keepBinder :: Name -> Check (Maybe ExactlyAdvice)
    keepBinder n = do
      options <- lookupRawNameInEnvironment (rawName n)
      let isField = not (null [ () | (_, _, KnownTerm _ tk) <- options, tk == Selector || tk == ComputedSelector ])
      if isField then pure (Just (KeepItField n)) else keep n

    -- Does the phrase read as its head applied to the items after it? Where it
    -- cannot be read at all the check of the operand says so, and the advice
    -- is withheld there as it is for any operand that does not check.
    appliesHead :: CheckEnv -> Anno -> [Expr Name] -> Name -> Bool
    appliesHead env ann items h = case phraseOutcome env ann items of
      PhraseReads (App _ m _) _ _ -> rawName m == rawName h
      PhraseReads _ _ _       -> False
      PhraseUnreadable _      -> True

-- | The names an @AKA@ on the head gave the declaration.
assumeAliases :: AppForm Resolved -> [Name]
assumeAliases (MkAppForm _ _ _ maka) = maybe [] (\ (MkAka _ ns) -> map getName ns) maka

-- | Read the job a term-form @ASSUME@ was doing off its checked signature
-- (see 'AssumeRole'). The type form, @… IS A TYPE@, never reaches here: it is
-- the first 'inferAssume' clause. @GIVETH A TYPE@ above a bare @ASSUME T@ does,
-- and is the same job.
assumeRoleOf :: FunTypeSig -> Type' Resolved -> AssumeRole
assumeRoleOf dHead declaredType =
  case declaredType of
    Type _    -> AssumeTypeRole
    InfVar {} -> AssumeUntypedRole
    TyApp _ r []
      | getUnique r `elem` ownTypeVariablesOf dHead
      , null (termInputTypesOf dHead) -> AssumeAnyTypeRole
    _         -> AssumeTermRole

-- | The declaration's own type variables (@GIVEN a IS A TYPE@ on its head).
ownTypeVariablesOf :: FunTypeSig -> [Unique]
ownTypeVariablesOf dHead =
  [ getUnique n | MkCheckInfo ns KnownTypeVariable _ <- dHead.arguments, n <- ns ]

-- | The types of the declaration's term inputs, in head order.
termInputTypesOf :: FunTypeSig -> [Type' Resolved]
termInputTypesOf dHead = [ ty | MkCheckInfo _ (KnownTerm ty _) _ <- dHead.arguments ]

-- | The pasteable line 'DeprecatedAssume' offers in place of a term-form
-- @ASSUME@. A term becomes @GIVEN name IS A type@ (the article is optional to
-- the parser and is the spelling every page teaches; a @FOR ALL@ type takes
-- none, because @IS A FOR ALL …@ does not parse); a head with inputs
-- (@ASSUME f x IS A BOOLEAN@ under @GIVEN x IS A BOOLEAN@) becomes a @GIVEN@ of
-- the corresponding function type. A @TYPICALLY@ default is left off the line:
-- TYPICALLY has been removed ('TypicallyRemoved' says so of the clause), and an
-- @ASSUME@'s default was never taken by a run, so the line without it keeps
-- every answer the file gives.
-- The type is replaced by a @<type>@ hole when it cannot be written down at
-- the destination: it mentions one of the declaration's own type variables
-- (a section @GIVEN@ has no @GIVEN a IS A TYPE@ of its own), it still holds
-- an inference variable (an input written without a type, @GIVEN n@, whose
-- gensym would otherwise reach the line), or no type was written at all. The
-- any-type role has no replacement line.
--
-- A name that is also a keyword usable in type-head position (@LIST@) is
-- printed bare by 'prettyLayout' and must be quoted here, since a @GIVEN@
-- parameter is not a type head.
assumeReplacementLine :: FunTypeSig -> Type' Resolved -> AssumeRole -> Maybe Text
assumeReplacementLine dHead declaredType = \ case
  AssumeTypeRole    -> Just ("DECLARE " <> prettyLayout dHead.rappForm)
  AssumeAnyTypeRole -> Nothing
  AssumeUntypedRole -> Just (givenLine "A <type>")
  AssumeTermRole
    | not (assumeLineSpellsType dHead declaredType) -> Just (givenLine "A <type>")
    | otherwise -> Just (givenLine (spellType fullType))
  where
    givenLine t = "GIVEN " <> headText <> " IS " <> t
    headText =
      let n = getName dHead.rappForm
      in case rawName n of
           NormalName t | Map.member t Lexer.keywords -> "`" <> t <> "`"
           _                                    -> prettyLayout n
    spellType t = case t of
      Forall {} -> prettyLayout t
      _         -> "A " <> prettyLayout t
    fullType = assumeLineType dHead declaredType

-- | The type the line 'assumeReplacementLine' offers declares: the declared
-- type, or the function type of the head's inputs to it.
assumeLineType :: FunTypeSig -> Type' Resolved -> Type' Resolved
assumeLineType dHead declaredType = case termInputTypesOf dHead of
  [] -> declaredType
  tys -> Fun emptyAnno [ MkOptionallyNamedType emptyAnno Nothing ty | ty <- tys ] declaredType

-- | Can the line write the type down at its destination? Not when the type
-- mentions one of the declaration's own type variables (a section @GIVEN@ has no
-- @GIVEN a IS A TYPE@ of its own) or still holds an inference variable; the line
-- then has a @<type>@ hole.
assumeLineSpellsType :: FunTypeSig -> Type' Resolved -> Bool
assumeLineSpellsType dHead declaredType =
  not (mentionsOwnTypeVariable fullType || hasInferenceVariable fullType)
  where
    fullType = assumeLineType dHead declaredType
    own = ownTypeVariablesOf dHead
    mentionsOwnTypeVariable = \ case
      Type _         -> False
      TyApp _ r ts   -> getUnique r `elem` own || any mentionsOwnTypeVariable ts
      Fun _ opts t'  -> any (\ (MkOptionallyNamedType _ _ ty) -> mentionsOwnTypeVariable ty) opts || mentionsOwnTypeVariable t'
      Forall _ _ t'  -> mentionsOwnTypeVariable t'
      InfVar {}      -> False

-- | The literal time stamp one of a @#TRACE@'s events carries, when it is not
-- a whole number: the @AT@ of @PARTY p DOES a AT t@, or the argument of
-- @WAITUNTIL t@. A percentage of a literal counts as the literal it stands
-- for, as the evaluator reads it (@50%@ is a half). Anything that is not a
-- literal is left alone: it has no value to read until it is evaluated.
--
-- The trace's own start is not looked at: @l4 explore@ reads it as its clock
-- and says itself what that leaves untried, whereas it reads no event stamp.
fractionalTraceStamp :: Expr Resolved -> Maybe (Rational, Maybe SrcRange)
fractionalTraceStamp = \ case
  Event _ (MkEvent _ _ _ at _) -> fractionalTraceStamp at
  App _ f [at] | getUnique f == waitUntilUnique -> fractionalTraceStamp at
  e | Just r <- literalStamp e, denominator r /= 1 -> Just (r, rangeOf e)
  _ -> Nothing
 where
  literalStamp :: Expr Resolved -> Maybe Rational
  literalStamp = \ case
    Lit _ (NumericLit _ r) -> Just r
    Percent _ e            -> (/ 100) <$> literalStamp e
    _                      -> Nothing

inferDirective :: Directive Name -> Check (Directive Resolved)
inferDirective (LazyEval ann e) = errorContext (WhileCheckingExpression e) do
  (re, _) <- pruneAvoidingDeferred $ inferExpr e
  pure (LazyEval ann re)
inferDirective (LazyEvalTrace ann e) = errorContext (WhileCheckingExpression e) do
  (re, _) <- pruneAvoidingDeferred $ inferExpr e
  pure (LazyEvalTrace ann re)
inferDirective (Check ann e) = errorContext (WhileCheckingExpression e) do
  (re, te) <- pruneAvoidingDeferred $ inferExpr e
  addError (CheckInfo te (rangeOf ann))
  pure (Check ann re)
inferDirective (Contract ann e t evs) = errorContext (WhileCheckingExpression e) do
  partyT <- fresh (NormalName "party")
  actionT <- fresh (NormalName "action")
  let contractT = contract partyT actionT
      eventT = event partyT actionT
  re <- pruneAvoidingDeferred $ checkExpr ExpectRegulativeContractContext e contractT
  -- A trace is DATED when its start is a DATE (Time Units card U4, accepted
  -- by Meng 2026-12-02, condition 1). A start that checks as a NUMBER is a
  -- number trace, exactly as before, even if it would also check as a DATE.
  -- A start that checks as neither is broken. Its trace is read as dated
  -- when it has events and every one of them checks as dated, so that the
  -- one error is the start's own; otherwise it is checked as a NUMBER, so its
  -- error is the one it always was. (Review of U4: a typo inside a DATE
  -- start was also reported once for each stamp, as a NUMBER expected, and
  -- named NUMBER for the start; decided by Claude 2026-12-03, pending Meng's
  -- review.)
  --
  -- A start that fits through what its own section binds is read as that;
  -- a later section's binding of the name, not inferred yet, which fits a
  -- NUMBER whatever the section's own is, is asked about only if neither fits
  -- (legalese/l4-ide#1339).
  startIsNumberOwn <- speculateOwn (True <$ prune (checkExpr ExpectRegulativeTimestampContext t number))
  startIsDateOwn <- if startIsNumberOwn
    then pure False
    else speculateOwn (True <$ prune (checkExpr ExpectRegulativeTimestampContext t date))
  let startFitsOwn = startIsNumberOwn || startIsDateOwn
  startIsNumber <- if startFitsOwn
    then pure startIsNumberOwn
    else speculate (True <$ prune (checkExpr ExpectRegulativeTimestampContext t number))
  startIsDate <- if startFitsOwn
    then pure startIsDateOwn
    else if startIsNumber
      then pure False
      else speculate (True <$ prune (checkExpr ExpectRegulativeTimestampContext t date))
  dated <- if
    | startIsNumber -> pure False
    | startIsDate   -> pure True
    | null evs      -> pure False
    | otherwise     -> speculate $ local (\ env -> env {datedTraceList = True}) $
        True <$ traverse (prune . flip (checkExpr ExpectRegulativeEventContext) eventT) evs
  rt <- if dated
    -- the start's own node records that the trace is dated: the evaluator,
    -- `l4 lts` and `l4 explore` read it there ('L4.Instant.isDatedStart')
    then setAnnResolvedType date Nothing =<< pruneAvoidingDeferred (checkExpr ExpectRegulativeTimestampContext t date)
    else pruneAvoidingDeferred $ checkExpr ExpectRegulativeTimestampContext t number
  -- On a dated trace each event written here, and each WAITUNTIL, is stamped
  -- with a DATE ('datedTraceList'); an event value built elsewhere keeps its
  -- NUMBER stamp and is not checked against the start: that hole stays open
  -- until EVENT is re-typed (T1).
  revs <- local (\ env -> env {datedTraceList = dated}) $
    traverse (pruneAvoidingDeferred . flip (checkExpr ExpectRegulativeEventContext) eventT) evs
  -- a stamp that is not a whole number is used as written; what is worth
  -- saying is what @l4 explore@ does not do with it. The start, @rt@, is
  -- left out on purpose: the explorer reads it (see 'fractionalTraceStamp')
  for_ (mapMaybe fractionalTraceStamp revs) \ (stamp, range) ->
    addError (FractionalTraceStamp stamp range)
  pure (Contract ann re rt revs)
inferDirective (AssertRefused ann e mmsg) = errorContext (WhileCheckingExpression e) do
  -- NOT checked against BOOLEAN: the asserted expression is expected to refuse,
  -- and a refusal is at any type, so the expression may have any type at all.
  -- The 'prune' is load-bearing for the same T4 reason as the sibling cases.
  (e', _) <- pruneAvoidingDeferred $ inferExpr e
  mmsg' <- traverse (\m -> pruneAvoidingDeferred $ checkExpr ExpectRefuseMessageContext m string) mmsg
  pure (AssertRefused ann e' mmsg')
inferDirective (Assert ann e) = errorContext (WhileCheckingExpression e) do
  -- The 'prune' is load-bearing: like the sibling directive cases above, we must
  -- collapse candidate results here, so that an ambiguous-but-well-typed expression
  -- surfaces as an 'AmbiguousTermError' diagnostic instead of leaking multiple
  -- results into 'runCheckUnique' (which calls 'error'). See specs/as-built/tc-soundness.md.
  e' <- pruneAvoidingDeferred $ checkExpr ExpectAssertContext e boolean
  pure (Assert ann e')

-- We process imports prior to normal scope- and type-checking. Therefore, this is trivial.
inferImport :: Import Name -> Check (Import Resolved)
inferImport (MkImport ann n mr) = do
  let otherModule = fmap (MkSrcRange zeroSrcPos zeroSrcPos 0) mr
  m <- def (overAnno (\(Anno extra _mrange _csns) -> Anno extra otherModule [mkHoleWithSrcRangeHint otherModule]) n)
  rn <- ref n m
  pure (MkImport ann rn mr)

inferSection :: Section Name -> Check (Section Resolved, [CheckInfo])
inferSection (MkSection ann mn maka mgiven topdecls) = do
  -- NOTE: we currently treat section names as defining occurrences, but they play no further role
  rmn <- traverse def mn
  rmaka <-
    case rmn of
      Nothing -> pure Nothing -- we do not support anonymous sections with AKAs
      Just rn -> traverse (inferAka rn) maka

  -- A section @GIVEN@'s @TYPICALLY@ is reported here, from the @GIVEN@ the
  -- section keeps, which still has its concrete syntax. The @ASSUME@ the
  -- checker elaborates each parameter into draws none ('reportTypicallyRemoved'),
  -- so a clause is reported once.
  for_ mgiven \ (MkGivenSig _ otns) ->
    for_ otns \ (MkOptionallyTypedName pann nm mTy mTypically) -> case mTy of
      -- a type parameter with a default is an error of its own, as on a rule
      -- ('rejectTypicallyOnType'), and a MAYBE means nothing for a type
      Just (Type _) -> pure ()
      _ -> reportTypicallyRemoved TypicallyOnSectionInput Nothing pann nm mTypically

  -- Push this section while inferring its bodies so that unqualified references
  -- resolve to the nearest enclosing section (lexical scoping).
  let elaborated = sectionGivenNames mgiven
      originOf d
        | isSectionBinderElaboration elaborated d = SectionGivenElaboration
        | otherwise                               = WrittenAssume
  (rtopdecls, topDeclExtends) <- withSectionStack mn maka $
    unzip <$> traverse (\ d -> inferTopDecl (originOf d) d) topdecls

  rmgiven <- traverse (resolveSectionGiven rtopdecls) mgiven

  pure (MkSection ann rmn rmaka rmgiven rtopdecls, concat topDeclExtends)

-- | Resolve a section's own @GIVEN@ (the section binder, R4) against the
-- elaborations that 'desugarSectionGivens' prepended to that section's
-- declarations.
--
-- The binder is DEFINED by its elaboration, so this must not 'def' anything: a
-- second defining occurrence of the same name in the same section would make
-- every reader ambiguous, which is precisely the failure R3 depends on
-- avoiding. Instead the elaboration's already-resolved name, type and
-- @TYPICALLY@ are reused, and the 'GivenSig' occurrence is recorded as a
-- reference to it — so the printed 'GivenSig' stays a faithful re-spelling of
-- the source and the binder keeps exactly one binding occurrence.
--
-- A parameter with no elaboration cannot arise while the invariant on
-- 'desugarSectionGivens' holds; it is dropped rather than reported, because a
-- diagnostic here would be about an internal inconsistency, not about the
-- user's program.
--
-- Each elaboration is consumed by AT MOST ONE parameter. A raw name is not a
-- key here: L4 has type-directed name resolution, so one spelling may be bound
-- several times at different types in a single @GIVEN@
-- (@ok\/section-given-tdnr.l4@), and 'desugarSectionGivens' then prepends one
-- elaboration per parameter, all of them sharing that spelling. Keying on the
-- name alone (@List.lookup@) sent every such parameter to the FIRST
-- elaboration, so the 'GivenSig' the checker produced held one binder repeated
-- at one type instead of n binders at n types — and since
-- 'L4.Print.prettyLayout' prints exactly this node while suppressing the
-- elaborations, @l4 batch@ and the REPL re-emitted a module that had lost every
-- binding after the first and no longer type-checked. Consuming the list
-- restores the one-to-one pairing the invariant already guarantees, while still
-- tolerating a pass that drops an elaboration: the orphaned parameter finds no
-- match and is dropped, as before.
resolveSectionGiven :: [TopDecl Resolved] -> GivenSig Name -> Check (GivenSig Resolved)
resolveSectionGiven rdecls (MkGivenSig gann otns) =
  MkGivenSig gann <$> resolveParams elaborations otns
 where
  elaborations :: [(RawName, (Resolved, Maybe (Type' Resolved), Maybe (Expr Resolved)))]
  elaborations =
    [ (rawName (getName rn), (rn, rmTy, rmTypically))
    | Assume _ (MkAssume _ _ (MkAppForm _ rn [] _) rmTy rmTypically) <- rdecls
    ]

  resolveParams ::
       [(RawName, (Resolved, Maybe (Type' Resolved), Maybe (Expr Resolved)))]
    -> [OptionallyTypedName Name]
    -> Check [OptionallyTypedName Resolved]
  resolveParams _ [] = pure []
  resolveParams unmatched (MkOptionallyTypedName pann nm _mTy _mTypically : otns') =
    case takeFirstNamed (rawName nm) unmatched of
      Nothing -> resolveParams unmatched otns'
      Just ((rn, rmTy, rmTypically), unmatched') -> do
        rnm <- ref nm rn
        (MkOptionallyTypedName pann rnm rmTy rmTypically :) <$> resolveParams unmatched' otns'

  -- 'List.lookup', but also returning the list with the matched entry removed.
  takeFirstNamed :: RawName -> [(RawName, a)] -> Maybe (a, [(RawName, a)])
  takeFirstNamed wanted = search []
   where
    search _       []                 = Nothing
    search skipped ((k, v) : rest)
      | k == wanted                   = Just (v, reverse skipped <> rest)
      | otherwise                     = search ((k, v) : skipped) rest

-- | A @WHERE@\/@LET@ local is a VALUE as far as a deonton inside it is
-- concerned ('asValue'): the machine attaches it to whatever obligation
-- names it, which need not be the one this local was written under.
inferLocalDecl :: LocalDecl Name -> Check (LocalDecl Resolved, [CheckInfo])
inferLocalDecl (LocalDecide ann decide) = asValue do
  checkEndsBecauseOnDecide decide
  refused <- refuseDefinitionsInMixfixForm decide
  (rdecide, extends) <- softprune $ (if refused then withoutWarnings else id) (inferDecide decide)
  pure (LocalDecide ann rdecide, extends)
inferLocalDecl (LocalAssume ann assume@(MkAssume _ _ (MkAppForm _ an _ _) _ _)) = asValue do
  rejectEndsBecause "an assumption" (Just (rawNameToText (rawName an))) ann
  (rassume, extends) <- softprune $ inferAssume WrittenLocalAssume assume
  pure (LocalAssume ann rassume, extends)

-- | Check an expression as a VALUE that may be handed to another obligation
-- — an argument to a function, a local definition — rather than as the
-- continuation the enclosing obligation runs itself: the enclosing
-- obligation is still visible (the anchor refusals of 'checkAnchor' read
-- where a deonton was written, §5.1.1's conservative reading), but is no
-- longer 'direct', so the empty-window check compares a bare @AFTER@ only
-- against @THE ARMING@ ('checkWindowNotEmpty'; adversarial pass of
-- 2026-09-16, round 2, R2-1).
asValue :: Check a -> Check a
asValue = local \ env -> env { enclosingObligation = (\ enc -> enc { direct = False }) <$> env.enclosingObligation }

-- | Check one of a deonton's own slots: its party, its action and
-- @PROVIDED@, its @AFTER@ and @WITHIN@, an @EVERY@'s join line. The machine
-- evaluates these in the obligation's environment as it is armed, where
-- @THE ARMING@ is bound ('L4.EvaluateLazy.Machine.withOwnArming',
-- 'L4.EvaluateLazy.Machine.joinLineEnv'), so a @THE ARMING@ written here is
-- not refused ('checkLifecycle', refusal 8). Never reset inside: anything
-- nested in a slot is evaluated in that same environment, or in one that
-- closes over it.
ownSlots :: Check a -> Check a
ownSlots = local \ env -> env { inOwnSlots = True }

-- | The 'AssumeOrigin' is read only by the 'Assume' case; 'inferSection'
-- computes it per declaration.
inferTopDecl :: AssumeOrigin -> TopDecl Name -> Check (TopDecl Resolved, [CheckInfo])
inferTopDecl _ (Declare ann declare@(MkDeclare _ _ (MkAppForm _ dn _ _) _)) = do
  rejectNonassertable "a declaration" (Just (rawNameToText (rawName dn))) ann
  rejectEndsBecause "a declaration" (Just (rawNameToText (rawName dn))) ann
  (rdeclare, extends) <- pruneAvoidingDeferred $ inferDeclare declare
  pure (Declare ann rdeclare, extends)
inferTopDecl _ (Decide ann decide) = do
  rejectNonassertableOnInput decide
  checkEndsBecauseOnDecide decide
  refuseExportedClausesWithoutGiven decide
  refused <- refuseDefinitionsInMixfixForm decide
  (rdecide, extends) <- pruneAvoidingDeferred $ (if refused then withoutWarnings else id) (inferDecide decide)
  -- A top-level rule's body, with its inputs, for the performer check to read
  -- a call through ('performerOfExpr'). Only here, and not in 'inferDecide':
  -- a @WHERE@ local is checked under 'softprune', which does not merge an
  -- outcome that recorded a body, and a local rule would then stop outcomes
  -- from merging that merge today.
  case rdecide of
    MkDecide _ _ (MkAppForm _ hd params@(_ : _) _) rbody ->
      modifying' #constBodies (Map.insert (getUnique hd) (params, rbody))
    _ -> pure ()
  pure (Decide ann rdecide, extends)
inferTopDecl origin (Assume ann assume@(MkAssume _ _ (MkAppForm _ an _ _) _ _)) = do
  rejectNonassertable "an input" (Just (rawNameToText (rawName an))) ann
  rejectEndsBecause "an assumption" (Just (rawNameToText (rawName an))) ann
  (rassume, extends) <- pruneAvoidingDeferred $ inferAssume origin assume
  pure (Assume ann rassume, extends)
inferTopDecl _ (Directive ann directive) = do
  rejectNonassertable "a directive" Nothing ann
  rejectEndsBecause "a directive" Nothing ann
  rdirective <- inferDirective directive
  pure (Directive ann rdirective, [])
inferTopDecl _ (Import ann import_) = do
  rejectNonassertable "an import" Nothing ann
  rejectEndsBecause "an import" Nothing ann
  rimport_ <- inferImport import_
  pure (Import ann rimport_, [])
inferTopDecl _ (Section ann sec) = do
  rejectNonassertable "a section heading or its inputs" Nothing (getAnno sec)
  rejectEndsBecause "a section heading or its inputs" Nothing (getAnno sec)
  (sec', extends) <- inferSection sec
  pure (Section ann sec', extends)
inferTopDecl _ (Timezone ann tzExpr) = errorContext (WhileCheckingExpression tzExpr) do
  rejectNonassertable "a timezone" Nothing ann
  rejectEndsBecause "a timezone" Nothing ann
  -- Both the 'errorContext' and the 'prune' are load-bearing (mirrors LazyEval):
  -- 'prune' collapses ambiguous candidates into an 'AmbiguousTermError' diagnostic
  -- (instead of crashing in 'runCheckUnique'), and the context supplies the
  -- source range for that diagnostic. See specs/as-built/tc-soundness.md.
  (rtzExpr, _ty) <- pruneAvoidingDeferred $ inferExpr tzExpr
  pure (Timezone ann rtzExpr, [])

-- | @\@nonassertable@ marks a named step; on anything else, above it or
-- among its lines, it is an error named for what it sits on, at the
-- annotation's own range ('L4.Parser.ResolveAnnotation' gives every mark on
-- such a construct to it).
rejectNonassertable :: Text -> Maybe Text -> Anno -> Check ()
rejectNonassertable what mname ann =
  for_ (ann ^. annNonassertable) \ na ->
    addError (NonassertableOnNonDefinition what mname (rangeOf na))

-- | The marks the resolver found on a definition's GIVEN lines
-- ('annNonassertableOnInputs'): one error each, naming the input on the
-- mark's line, or the next one when the mark has a line of its own among
-- them; on every surface, since 'L4.Export.isNonassertableDecide' never
-- reads these.
rejectNonassertableOnInput :: Decide Name -> Check ()
rejectNonassertableOnInput decide@(MkDecide _ (MkTypeSig _ (MkGivenSig _ inputs) _) _ _) =
  for_ (getAnno decide ^. annNonassertableOnInputs) \ na -> do
    let lineOf :: Maybe SrcRange -> Maybe Int
        lineOf = fmap (\ r -> r.start.line)
        markLine = lineOf (rangeOf na)
        inputName (MkOptionallyTypedName _ n _ _) = rawNameToText (rawName n)
        atOrAfter :: OptionallyTypedName Name -> Bool
        atOrAfter (MkOptionallyTypedName _ n _ _) = lineOf (rangeOf n) >= markLine
        mname = case (filter atOrAfter inputs, reverse inputs) of
          (next : _, _) -> Just (inputName next)
          ([], lastInput : _) -> Just (inputName lastInput)
          ([], []) -> Nothing
    addError (NonassertableOnNonDefinition "an input" mname (rangeOf na))

-- | @\@ends-because@ vouches for a definition; on anything else, above it or
-- among its lines, it is an error named for what it sits on, at the
-- annotation's own range ('L4.Parser.ResolveAnnotation' gives every mark on
-- such a construct to it). Unlike @\@nonassertable@ it is also refused for an
-- assumption written in a WHERE or LET.
rejectEndsBecause :: Text -> Maybe Text -> Anno -> Check ()
rejectEndsBecause what mname ann =
  for_ (ann ^. annEndsBecause) \ eb ->
    addError (EndsBecauseOnNonDefinition what mname (rangeOf eb))

-- | What is wrong with the @\@ends-because@ marks of a definition, top-level
-- or local: one on one of its GIVEN lines is an error each, naming the input
-- on the mark's line, or the next one when the mark has a line of its own
-- among them; and a mark above it with no reason is an error. Neither stops
-- the definition being checked.
checkEndsBecauseOnDecide :: Decide Name -> Check ()
checkEndsBecauseOnDecide decide@(MkDecide _ (MkTypeSig _ (MkGivenSig _ inputs) _) appForm _) = do
  for_ (getAnno decide ^. annEndsBecauseOnInputs) \ eb -> do
    let lineOf :: Maybe SrcRange -> Maybe Int
        lineOf = fmap (\ r -> r.start.line)
        markLine = lineOf (rangeOf eb)
        inputName (MkOptionallyTypedName _ n _ _) = rawNameToText (rawName n)
        atOrAfter :: OptionallyTypedName Name -> Bool
        atOrAfter (MkOptionallyTypedName _ n _ _) = lineOf (rangeOf n) >= markLine
        mname = case (filter atOrAfter inputs, reverse inputs) of
          (next : _, _) -> Just (inputName next)
          ([], lastInput : _) -> Just (inputName lastInput)
          ([], []) -> Nothing
    addError (EndsBecauseOnNonDefinition "an input" mname (rangeOf eb))
  for_ (getAnno decide ^. annEndsBecause) \ eb ->
    when (Text.null (Text.strip (getEndsBecauseReason eb))) $
      addError (EndsBecauseNeedsReason (Just (rawNameToText (rawName (getName appForm)))) (rangeOf eb))

-- TODO: Somewhere near the top we should do dependency analysis. Note that
-- there is a potential problem. If we use type-directed name resolution but
-- also allow forward references, then how are we going to determine mutual
-- recursion? Optimistically, pessimistically, something in between?
--
inferProgram :: Module  Name -> Check (Module  Resolved, [CheckInfo])
inferProgram (MkModule ann uri section) = do
  (rsections, extends) <- inferSection section
  pure (MkModule ann uri rsections, extends)

-- | This covers constants and functions being defined.
--
-- These have an optional type signature. We require some compatibility between
-- the formal arguments given in the definition itself, and the formal arguments
-- given in the type signature.
--
-- TODO: This is more complicated due to potential polymorphism.
--
inferDecide :: Decide Name -> Check (Decide Resolved, [CheckInfo])
inferDecide dec@(MkDecide ann tysig _appForm expr) = do
  decideErrorContext dec do
    -- An @nonexhaustive-decorated definition is declared deliberately partial by
    -- its author (not defined for all inputs; evaluation fails outside the
    -- domain), so the non-exhaustive-CONSIDER warning is silenced for its
    -- whole body, WHERE-bound helpers included. Redundancy warnings stay
    -- active. See 'L4.Export.isNonexhaustiveDecide' / 'DescFlags'.
    withNonexhaustiveFlag $ lookupFunTypeSigByAnno ann >>= \ dHead -> do
        -- The respelled inputs come first, so that each input's own name is
        -- the one its entity is recorded under.
        -- Each input by where its GIVEN line writes it, which is how a read of one
        -- of its fields is traced back to it when the rule's head does not name it
        -- ('checkOpenedRead').
        let MkTypeSig _ (MkGivenSig _ givens) _ = tysig
            declared = Map.fromList
              [ (r, getUnique res)
              | MkOptionallyTypedName _ n _ _ <- givens
              , Just r <- [rangeOf n]
              , ci <- dHead.arguments
              , res <- ci.names
              , rawName (getOriginal res) == rawName n
              ]
        decide <- local (\ env -> env { inputAt = Map.union declared env.inputAt }) $ extendKnownMany (clauseInputSpellings dec dHead <> dHead.arguments) $ do
          rexpr <- settleOneClause do
            rexpr <- checkExpr (ExpectDecideSignatureContext (rangeOf dHead.resultType)) expr dHead.resultType
            -- Clause-matrix exhaustiveness for multi-clause pattern-matching
            -- groups (spec §14.7): runs AFTER the body is checked, so
            -- 'applySubst' can resolve untyped-GIVEN inference variables, and
            -- INSIDE 'extendKnownMany', so the GIVEN binders' entityInfo
            -- entries (the column types) are in scope.
            answered <- checkClauseMatrix dec dHead
            pure (rexpr, answered)
          -- See Note [Adding type information to all binders]
          MkDecide dHead.anno
            <$> traverse resolvedType dHead.rtysig
            <*> traverse resolvedType dHead.rappForm
            <*> pure rexpr
            >>= nlgDecide
        -- Capture the body of top-level *nullary* constants (e.g. action
        -- constants like `eat MEANS Action OF Eater, "eat"`) so the rung-3
        -- value-level actor-agreement check can recover an action's actor
        -- field from its definition. Functions (appform with arguments) are
        -- not record values, so we skip them.
        case decide of
          MkDecide _ _ (MkAppForm _ hd [] _) rbody ->
            modifying' #constBodies (Map.insert (getUnique hd) ([], rbody))
          _ -> pure ()
        pure (decide, [dHead.name])
  where
    withNonexhaustiveFlag :: Check a -> Check a
    withNonexhaustiveFlag
      | Export.isNonexhaustiveDecide dec
          = local (\env -> env { inNonexhaustiveDecide = True })
      | otherwise                  = id

-- | Settle the missing-branch warnings of a one-clause group's generated
-- CONSIDERs, once the clause-matrix analysis has run (@m@ returns whether it
-- reached a verdict on the missing clauses).
--
-- A one-clause group's generated CONSIDERs miss exactly what the clause
-- misses, so 'checkConsider' still reports them; but in WHEN terms, located
-- nowhere. When the matrix reached a verdict, it has said the same thing as a
-- clause, at the clause, so they are withdrawn. When it gave up (an @EXACTLY@
-- it cannot read, or more missing clauses than it lists even after the
-- coarse tier of 'analyseResolvedRows'), they are the only warning the group
-- gets, and are kept, moved to the definition's own location.
-- A group of two clauses or more never reaches here: its generated CONSIDERs
-- do not report at all.
--
-- Only warnings are dropped, so no candidate's viability changes.
settleOneClause :: Check (a, Bool) -> Check a
settleOneClause m = do
  ctx <- asks (.errorContext)
  MkCheck \ path e s ->
    [ (settle ctx w, s') | (w, s') <- runOn path e s m ]
  where
    settle ctx w =
      let (diags, (a, answered)) = runWith w
          keep d@(MkCheckErrorWithContext k _)
            | isOneClauseMissing d = if answered then Nothing else Just (MkCheckErrorWithContext k ctx)
            | otherwise            = Just d
      in foldr With (Plain a) (mapMaybe keep diags)
    -- 'checkConsider' runs under the 'WhileCheckingExpression' context of its
    -- own CONSIDER, so the mark is on the node at the head of the context.
    isOneClauseMissing = \ case
      MkCheckErrorWithContext (CheckWarning (PatternMatchesMissing _ _)) (WhileCheckingExpression (Consider a _ _) _)
        | Just (PmConsider g _ _) <- view annPmSynthetic a -> g.clauseCount == 1
      _ -> False

-- | The error context for checking a definition.
--
-- The local definitions a multi-clause group is compiled to ('PmFallthrough',
-- see 'L4.Parser.matchClauses') add none: the clauses they hold belong to the
-- group's own definition, which is already the enclosing context, and their
-- names are ones the drafter never wrote and must never be shown.
decideErrorContext :: Decide Name -> Check a -> Check a
decideErrorContext (MkDecide ann _ appForm _) = case view annPmSynthetic ann of
  Just (PmFallthrough _) -> id
  Just (PmUnreachable _) -> id
  _ -> errorContext (WhileCheckingDecide (getName appForm))

-- | Is this local definition one a multi-clause group is compiled to (see
-- 'L4.Parser.matchClauses')?
isClausesBinding :: LocalDecl n -> Bool
isClausesBinding = \ case
  LocalDecide _ (MkDecide ann _ _ _) -> case view annPmSynthetic ann of
    Just (PmFallthrough _) -> True
    Just (PmUnreachable _) -> True
    _ -> False
  LocalAssume {} -> False

-- | A multi-clause group whose clauses have a different number of patterns
-- than its GIVEN names inputs, a GIVEN that declares only type parameters
-- included. The desugarer then made up a name for each input
-- ('L4.Parser.desugarPatternClauses'), so the GIVEN and the definition
-- disagree on every name, and every message about that would be about names
-- the drafter never wrote. Say what is wrong once, at the first clause, and
-- check the group as if its GIVEN named the made-up inputs, untyped, after any
-- type parameters it declares, so that nothing else is reported about them.
--
-- The inputs the GIVEN does name are no inputs of the group, but a clause
-- body may still read one; each is kept in scope at the type the GIVEN
-- declares ('givenInputsInScope'), so that such a body is checked as written
-- and draws no error about the name.
--
-- Returns the signature to check the definition against, and those inputs.
clauseInputsAgainstGiven :: Decide Name -> Check (TypeSig Name, [OptionallyTypedName Name])
clauseInputsAgainstGiven dec@(MkDecide ann tysig@(MkTypeSig tann (MkGivenSig gann otns) mgiveth) appForm _) =
  case view annPmMatrix ann of
    Just matrix | givenMisnamesInputs dec -> do
      let firstHead = listToMaybe matrix.clauses >>= (.headRange)
          givenInputs = filter isTerm otns
      addError (ClausePatternCountMismatch firstHead (getName appForm) (length matrix.scrutinees) (length givenInputs))
      pure (MkTypeSig tann (MkGivenSig gann (filter (not . isTerm) otns <> map untyped matrix.scrutinees)) mgiveth, givenInputs)
    _ -> pure (tysig, [])
  where
    untyped n = MkOptionallyTypedName emptyAnno n Nothing Nothing

-- | The inputs a GIVEN names when they are no inputs of its multi-clause group
-- ('clauseInputsAgainstGiven'), in scope at the type the GIVEN declares, or at
-- one nothing constrains when it declares none. Run where the GIVEN's type
-- parameters are in scope, so that a declared type may mention them.
givenInputsInScope :: [OptionallyTypedName Name] -> Check [CheckInfo]
givenInputsInScope = traverse \ (MkOptionallyTypedName _ n mty _) -> do
  rn <- def n
  ty <- maybe (fresh (rawName n)) inferType mty
  pure (makeKnown rn (KnownTerm ty Local))

-- | Does this multi-clause group have a GIVEN, but not one that names one
-- input per pattern? (The desugarer made up the inputs' names when it does
-- not; with no GIVEN at all, that is how the inputs are meant to be named.)
givenMisnamesInputs :: Decide Name -> Bool
givenMisnamesInputs (MkDecide ann (MkTypeSig _ (MkGivenSig _ otns) _) _ _) =
  case view annPmMatrix ann of
    Just matrix -> matrix.synthesizedScrutinees && not (null otns)
    Nothing     -> False

-- | Refuse an @\@export@ of a definition written as clauses with patterns,
-- one clause or several, with no GIVEN (ruling M2, option A, 2026-10-08). The
-- desugarer made up its inputs' names ('L4.Parser.generatedName'), and
-- nothing declares their types, so an export would publish inputs that no
-- request can name and that have no declared type to check a value against:
-- jl4-service published @input 1@ and @input 2@, typed "object", and every
-- call failed. Every spelling of @\@export@ counts, as it does for
-- publication ('L4.Export.isExportedDecide'). Clauses with a GIVEN that
-- misnames their inputs are already refused ('clauseInputsAgainstGiven'), and
-- are not refused twice.
--
-- The error is at the @\@export@, which is where the GIVEN it asks for goes.
-- 'L4.Export.isExportedDecide' holds only where there is an @\@export@, and
-- that is parsed from source tokens, so it has a range; the first clause's
-- head is a defensive fallback.
-- Only top-level definitions are published, so 'inferTopDecl' calls this.
refuseExportedClausesWithoutGiven :: Decide Name -> Check ()
refuseExportedClausesWithoutGiven dec@(MkDecide ann (MkTypeSig _ (MkGivenSig _ otns) _) appForm _) =
  case view annPmMatrix ann of
    Just matrix
      | matrix.synthesizedScrutinees
      , not (null matrix.scrutinees)
      , null otns
      , Export.isExportedDecide dec ->
          let at = (view annDesc ann >>= rangeOf) <|> (listToMaybe matrix.clauses >>= (.headRange))
          in addError (ExportedClausesWithoutGiven at (getName appForm))
    _ -> pure ()

-- | Refuse a definition, or a clause, written the way a mixfix rule in scope
-- is written, but not with that rule's inputs.
--
-- A mixfix rule, such as @c `costs` n MEANS n@, is one definition, found by
-- its words wherever it is called, and has no clauses. A line written in its
-- form for one case of it, @Red `costs` 0 MEANS 1@ (a clause, for its
-- literal) or @Red `costs` n MEANS 1@ (a definition), was read as a rule
-- named @Red@ with the inputs @costs@ and the rest: the file checked, and
-- @Red `costs` 0@ went on giving the one definition's answer, 0, where the
-- line meant 1 (found by the pre-review of legalese\/l4-ide#545,
-- 2026-10-13). What the drafter meant is plain from the line, so it is
-- refused, once.
--
-- A line is written like a rule when it has the rule's words where the rule
-- has them, none of them an input its GIVEN names, and as many tokens as the
-- rule. A definition so written is that rule's own, or another of the same
-- words for other types, when every token where the rule has an input is an
-- input its GIVEN names; one that holds a name which is none is refused. A
-- definition whose GIVEN names, where the rule has a word, an input of its
-- own (@total plus y@ with a GIVEN of @plus@ and @y@) is a rule called
-- @total@ that takes those two, beside a rule @a `plus` b@, and is not
-- touched. A clause is never a rule's own, so a clause so written is refused.
--
-- Says whether it refused the definition. A refused definition is still
-- checked, for what it holds, but gives no warnings ('withoutWarnings'): read
-- as what it is not, its clauses miss cases they were never meant to have.
--
-- The rules are those in scope where the definition is: the module's own and
-- its imports', and those of the definitions around it.
--
-- A clause that begins with an input of its GIVEN and then a word that is
-- none, the other sign, needs no rules, and the parser refuses it
-- ('L4.Parser.mixfixFormClause').
refuseDefinitionsInMixfixForm :: Decide Name -> Check Bool
refuseDefinitionsInMixfixForm (MkDecide ann sig (MkAppForm _ hd args _) _) = do
  registry <- asks (.mixfixRegistry)
  let rules = nubOrdOn (.pattern) [ info | sigs <- Map.elems registry.byCanonicalName, Just info <- map (.mixfixInfo) sigs ]
      writtenAs toks =
        [ info
        | info <- rules
        , length info.pattern == length toks
        , and (zipWith slotHolds info.pattern toks)
        ]
      slotHolds = \ case
        MixfixKeyword kw -> \ tok -> tok == Just kw && kw `notElem` inputNames
        MixfixParam _    -> const True
  case view annPmMatrix ann of
    Just matrix ->
      case [ (cl.headRange, rule) | cl <- matrix.clauses, rule : _ <- [writtenAs (Just (rawName cl.clauseHead) : map barePattern cl.patterns)] ] of
        (r, rule) : _ -> True <$ addError (ClauseInMixfixForm r (showMixfixPattern rule))
        [] -> pure False
    Nothing ->
      let toks = hd : args
          strays rule = [ t | (MixfixParam _, t) <- zip rule.pattern toks, rawName t `notElem` inputNames ]
      in case [ (rule, stray) | rule <- writtenAs (map (Just . rawName) toks), stray : _ <- [strays rule] ] of
        (rule, stray) : _ -> True <$ addError (DefinitionInMixfixForm (rangeOf hd) (showMixfixPattern rule) stray)
        [] -> pure False
  where
    inputNames = givenParamNames sig
    barePattern = \ case
      PatApp _ n [] -> Just (rawName n)
      _             -> Nothing

-- | A mixfix rule's form as it is written, such as @c `costs` n@.
showMixfixPattern :: MixfixInfo -> Text
showMixfixPattern info = Text.unwords (map word info.pattern)
  where
    word = \ case
      MixfixKeyword kw -> "`" <> rawNameToText kw <> "`"
      MixfixParam n    -> rawNameToText n

-- | The names a multi-clause group's generated CONSIDERs read its GIVEN
-- inputs by ('L4.Parser.scrutineeRef'): each input's name respelled with
-- 'PreDef', which no source can write, made another name of the same input.
-- A pattern variable that a clause binds, which may have the input's name,
-- then cannot capture the reference. A group with no GIVEN for its inputs
-- needs none: the desugarer's names for them are spelled so already.
clauseInputSpellings :: Decide Name -> FunTypeSig -> [CheckInfo]
clauseInputSpellings dec dHead = case view annPmMatrix (getAnno dec) of
  Just matrix | not matrix.synthesizedScrutinees ->
    [ makeKnown (Def (getUnique r) (MkName (getAnno o) (PreDef (nameToText o)))) ci.checkEntity
    | ci <- dHead.arguments
    , r <- ci.names
    , let o = getOriginal r
    , rawName o `elem` map rawName matrix.scrutinees
    ]
  _ -> []

-- | Check the @LET@ a multi-clause group is compiled to: a binding of the
-- clauses not yet tried ('PmFallthrough', or 'PmUnreachable' after a clause
-- that matches every input), and the current clause, which refers to it.
--
-- Three things differ from an ordinary @LET@, so that what is reported is about
-- the clauses as the drafter wrote them:
--
-- * __Source order.__ The current clause is checked BEFORE the binding of the
--   clauses after it, so the first clause, not the last, settles anything the
--   signature left open: with no GIVETH, a body of the wrong type in a later
--   clause is the one reported, not the earlier clauses that agree.
--
-- * __The group's result type.__ The binding's result IS the group's result,
--   so it is given the type this @LET@ is checked against before its body is
--   checked. A wrong body is then reported at that body, against the declared
--   GIVETH when there is one ("must match its type signature at …"), as in the
--   first clause. Left to inference, the mismatch surfaced where the binding is
--   referenced, a node the drafter never wrote, at no location; and the
--   result type of unreachable clauses, never referenced, was compared with
--   nothing.
--
-- * __Unreachable clauses__ ('PmUnreachable') are checked, but can change
--   nothing. The current clause, which matches every input and never refers
--   to them, is checked outside their binding, so no name in it can resolve
--   to the binding. They are checked against the group's type as it stands,
--   'speculatively': a type error in them is reported, but what they would
--   have inferred (an untyped input taken to be a BOOLEAN, a result taken to
--   be a list of text) is discarded, so a clause that never runs cannot make a
--   caller of the group ill-typed. And they are dropped from the checked tree,
--   so evaluation and every exporter see the group as before they were
--   checked at all.
--
-- The binding has no GIVETH of its own, so its result type is a fresh
-- variable, and unifying it with the group's type cannot fail and adds only a
-- constraint every reference to it already implies.
checkClausesLet :: ExpectationContext -> Anno -> [LocalDecl Name] -> Expr Name -> Type' Resolved -> Check (Expr Resolved)
checkClausesLet ec ann ds e t
  | all isUnreachableClauses ds = do
      re <- checkExpr ec e t >>= nlgExpr
      speculatively $ withScanTypeAndSigEnvironment preScanDecl scanDecl scanFuns ds \ _ ->
        traverse_ inferLocalDecl ds
      pure re
  | otherwise =
      withScanTypeAndSigEnvironment preScanDecl scanDecl scanFuns ds \ rdecides -> do
        re <- extendKnownMany (map (.name) rdecides) do
          re <- checkExpr ec e t
          nlgExpr re
        rds <- traverse (fmap fst . (firstM nlgLocalDecl <=< inferLocalDecl)) ds
        setAnnResolvedType t Nothing (LetIn ann rds re)
  where
    preScanDecl = mapMaybeM scanTyDeclLocalDecl
    scanDecl = mapMaybeM inferTyDeclLocalDecl
    scanFuns = mapMaybeM scanFunSigLocalDecl >=> traverse giveGroupResult
    giveGroupResult :: FunTypeSig -> Check FunTypeSig
    giveGroupResult sig
      | isJust (view annPmSynthetic sig.anno) = do
          void (unify sig.resultType t)
          pure sig { resultType = t }
      | otherwise = pure sig
    isUnreachableClauses = \ case
      LocalDecide _ (MkDecide dann _ _ _)
        | Just (PmUnreachable _) <- view annPmSynthetic dann -> True
      _ -> False

-- | Run a check for its diagnostics only: keep what it reports, and throw away
-- everything it learned (the substitution, and what it recorded for hovers),
-- except the supply of fresh names, so that names stay unique. The opposite of
-- 'quietly', which keeps the result and drops the diagnostics. The kept
-- diagnostics have the discarded substitution applied first, so a type they
-- mention prints as what was inferred, not as a bare inference variable.
speculatively :: Check a -> Check ()
speculatively m = MkCheck \ _ e s ->
  [ (foldr With (Plain ()) diags', s { supply = s''.supply, plural = s'.plural, deferredChoices = s'.deferredChoices })
  | (w, s') <- runCheck (fullSearch m) e s
  , let (diags, _) = runWith w
  , (w', s'') <- take 1 (runCheck (traverse applySubst diags) e s')
  , let (_, diags') = runWith w'
  ]

-- | Exhaustiveness for a multi-clause DECIDE\/MEANS pattern-matching group,
-- run over the SOURCE clause matrix the parser attached to the fused
-- Decide's annotation ('Extension.pmMatrix') — the desugared tree cannot be
-- analysed instead: 'L4.Parser.matchClauses' gives every non-final clause
-- an OTHERWISE (the fall-through reference), so only the final clause's
-- CONSIDERs can be missing anything, and what they miss is a WHEN branch
-- nobody wrote, not a clause (spec §14.7).
--
-- Every group is analysed here, one clause or many; the CONSIDERs the group is
-- compiled to never warn about missing branches themselves (see
-- 'checkConsider'), so nothing is reported twice.
--
-- The same analysis finds the clauses that can never be tried, which are
-- reported with the clauses after a clause that matches anything (see
-- 'warnUnreachableClauses').
--
-- Every bail below is FAIL-OPEN to no-warning, the same contract as
-- 'literalTiers': no warning is better than a wrong one or a hang.
checkClauseMatrix :: Decide Name -> FunTypeSig -> Check Bool
checkClauseMatrix dec dHead =
  case view annPmMatrix (getAnno dec) of
    -- The clauses do not match the GIVEN ('clauseInputsAgainstGiven'), so
    -- which clauses are missing, or never used, is a question to ask once
    -- they do. Saying it is settled also withdraws a one-clause group's
    -- CONSIDER warnings ('settleOneClause').
    Just matrix | givenMisnamesInputs dec -> do
      warnLaterClauseAnnotations matrix (getName dHead.rappForm)
      pure True
    Just matrix -> do
      warnLaterClauseAnnotations matrix (getName dHead.rappForm)
      recordInputPatterns matrix
      (answered, redundant, byNewName) <- analyseMatrix matrix
      warnUnreachableClauses matrix (getName dHead.rappForm) redundant byNewName
      pure answered
    Nothing -> pure False
  where
    MkAppForm _ _ colScruts _ = dHead.rappForm

    -- | A pattern that is its input's own name compiles to nothing
    -- ('L4.Parser.patAlwaysMatchesAs'), so no checked node sits under it.
    -- Record the input's type there, so that hover on it answers as it does
    -- on the input, not with whatever node encloses it.
    recordInputPatterns :: PmMatrix -> Check ()
    recordInputPatterns matrix = do
      ei <- asks (.entityInfo)
      for_ matrix.clauses \ cl ->
        for_ (zip colScruts cl.patterns) \ (r, p) -> case p of
          PatApp _ n []
            | rawName n == rawName (getName r)
            , Just range <- rangeOf n
            , Just (_, KnownTerm ty _) <- Map.lookup (getUnique r) ei
            -> addInfoForSrcRange range (TypeInfo ty (Just Local))
          _ -> pure ()

    -- @nonexhaustive: the author declares the group deliberately partial, so
    -- the missing-clause warning is silenced. Unreachable clauses are a bug
    -- regardless, as a redundant branch is in 'checkConsider'.
    warnMissing = not (Export.isNonexhaustiveDecide dec)

    -- | Warns about missing clauses. Returns whether it reached a verdict on
    -- them (not when it bails, nor when there are more than it lists), the
    -- indices of the clauses it found redundant (none when it bails), and the
    -- first clause that matches every input because its patterns are new
    -- names, with those names ('newNameCatchAll').
    --
    -- The patterns are resolved even where the analysis of missing clauses
    -- stands down for an @EXACTLY@ it cannot read ('clauseVerdict'), because
    -- reading a name as new or as a value does not depend on it; the hints
    -- about names that look like values ('hintSuspiciousClausePatterns')
    -- come from the same resolution.
    analyseMatrix :: PmMatrix -> Check (Bool, [Int], Maybe (Int, [Name]))
    analyseMatrix matrix = do
      ei <- asks (.entityInfo)
      let clauseRows = matrix.clauses
          -- Column-count mismatch with any clause bails (mirrors
          -- 'L4.Parser.matchOne', which ignores extra patterns).
          columnCountOk =
            not (null colScruts)
              && all (\ cl -> length cl.patterns == length colScruts) clauseRows
          -- Column types, read off the GIVEN binders' entityInfo entries
          -- (in scope: we are called inside @extendKnownMany
          -- dHead.arguments@); NOT via 'getEntityInfo', which reports a
          -- 'MissingEntityInfo' error on a miss.
          mColTypes =
            traverse
              (\ r -> case Map.lookup (getUnique r) ei of
                  Just (_, KnownTerm ty _) -> Just ty
                  _ -> Nothing)
              colScruts
      case mColTypes of
        Just colTypes0 | columnCountOk -> do
          colTypes <- traverse applySubst colTypes0
          -- Re-resolve each clause's patterns against the column types,
          -- 'quietly': the same patterns were already checked inside the
          -- desugared tree, so all diagnostics are discarded (re-emitting
          -- would duplicate every error), and any pattern with no viable
          -- (error-free) candidate bails the whole analysis. EXCEPT the
          -- column-wildcard idiom, which must be intercepted BEFORE
          -- resolution: see 'patIsColumnWildcard'.
          rpatssM <-
            forM clauseRows \ cl ->
              forM (zip3 cl.patterns colTypes colScruts) \ (pat, ty, scrutR) ->
                if patIsColumnWildcard scrutR pat
                  then pure (Just (PatVar (getAnno pat) scrutR))
                  else quietly do
                    (rpat, _) <- checkPattern (ExpectPatternScrutineeContext (Var emptyAnno scrutR)) pat ty
                    -- The substitution this check extends is dropped with
                    -- the rest of its state, so the types the annotations
                    -- of a nested pattern carry are resolved against it
                    -- before it goes: 'clauseVerdict' reads them, and an
                    -- inference variable left there stands the group down.
                    -- Each pattern has its own, so this is once per pattern,
                    -- not once per group; a type is resolved as it is read
                    -- ('substituteInfVars').
                    subst <- use #substitution
                    pure ((gplate @(Type' Resolved) %~ substituteInfVars subst) rpat)
          case traverse sequence rpatssM of
            Just rpatss
              | all (all patternInfoComplete) rpatss -> do
                  hintSuspiciousClausePatterns matrix ei colTypes rpatss
                  -- An EXACTLY the analysis cannot read drops its clause or
                  -- stands the group down ('clauseVerdict'); every other
                  -- pattern, literals included, is analysed.
                  let ctorSets = constructorsInScopeFromEntityInfo ei
                      verdicts = map (clauseVerdict ei ctorSets colTypes colScruts) rpatss
                      counted =
                        [ (cl, rpats)
                        | (cl, rpats, ClauseCounts) <- List.zip3 clauseRows rpatss verdicts
                        ]
                  (answered, overCap, redundant) <-
                    if BailGroup `elem` verdicts
                      then pure (False, False, [])
                      else analyseResolvedRows matrix ei (ClauseCoversNothing `elem` verdicts) rpatss counted
                  -- Where there is no verdict, a one-clause group's CONSIDERs
                  -- report a WAITUNTIL themselves, as they do the rest. Past
                  -- the cap the group stays silent ('literalTiers'): a list of
                  -- the WAITUNTILs alone would read as every clause still
                  -- needed.
                  unless (answered || overCap || length matrix.clauses < 2) do
                    reportMissing matrix (withWaitUntils rpatss [])
                  pure (answered, redundant, newNameCatchAll matrix rpatss)
            resolved -> do
              -- A WAITUNTIL is found from the rows alone, so it is reported
              -- where the analysis stands down too.
              for_ resolved \ rpatss ->
                unless (length matrix.clauses < 2) do
                  reportMissing matrix (withWaitUntils rpatss [])
              pure (False, [], Nothing)
        _ -> pure (False, [], Nothing)

    -- | These missing rows, and one for each WAITUNTIL that neither they nor
    -- the clauses match ('missingWaitUntils').
    withWaitUntils :: [[Pattern Resolved]] -> [[Pattern Resolved]] -> [[Pattern Resolved]]
    withWaitUntils rpatss rows =
      rows <> map (zipWith renderColumnWildcard colScruts) (missingWaitUntils rpatss rows)

    reportMissing :: PmMatrix -> [[Pattern Resolved]] -> Check ()
    reportMissing matrix rows =
      unless (null rows || not warnMissing) do
        case hullRange matrix of
          -- R2: the warning must anchor at a real source range; if none
          -- can be produced at all, do not emit.
          Nothing -> pure ()
          Just hull ->
            addWarning (PatternClausesMissing hull (getName dHead.rappForm) (length matrix.clauses) rows)

    -- | The first clause whose every pattern matches anything, when at least
    -- one of them does so because it is a new name rather than its input's
    -- own name (the parser already knows of a clause whose patterns are all
    -- input names: 'PmMatrix' @catchAll@). A pattern that is a new name
    -- resolves to a 'PatVar' of that name; a column wildcard to a 'PatVar' of
    -- the input ('patIsColumnWildcard').
    newNameCatchAll :: PmMatrix -> [[Pattern Resolved]] -> Maybe (Int, [Name])
    newNameCatchAll matrix rpatss =
      listToMaybe
        [ (i, newNames)
        | (i, cl, rpats) <- List.zip3 [0 ..] matrix.clauses rpatss
        , all isVarPattern rpats
        , let newNames =
                [ n
                | (PatVar _ r, s, PatApp _ n []) <- List.zip3 rpats colScruts cl.patterns
                , rawName (getName r) /= rawName (getName s)
                ]
        , not (null newNames)
        ]
      where
        isVarPattern = \ case
          PatVar {} -> True
          _ -> False

    -- | 'hintSuspiciousBinders' for the clauses of the group, in their terms:
    -- a pattern that is a new name close to a value of its input's type that
    -- no clause matches in that column. (The CONSIDERs the clauses compile to
    -- leave this hint to here: each sees only its own clause, so a value
    -- another clause matches would look uncovered to it.)
    hintSuspiciousClausePatterns :: PmMatrix -> EntityInfo -> [Type' Resolved] -> [[Pattern Resolved]] -> Check ()
    hintSuspiciousClausePatterns matrix ei colTypes rpatss = do
      let ctorSets = constructorsInScopeFromEntityInfo ei
      for_ (List.zip3 [0 :: Int ..] colTypes colScruts) \ (j, colTy, s) -> do
        let column = mapMaybe (listToMaybe . drop j) rpatss
            ctors = case colTy of
              TyApp _ r _ -> Map.findWithDefault [] (getUnique r) ctorSets
              _           -> []
            covered = Set.fromList [ getUnique c | PatApp _ c _ <- column ]
            uncovered = filter (\ c -> getUnique c `Set.notMember` covered) ctors
        for_ column \ case
          PatVar _ binder
            | rawName (getName binder) /= rawName (getName s)
            , Just ctor <- find (resemblesConstructor (lastNameSegment (getName binder))) uncovered ->
                addError (SuspiciousClausePattern (getName dHead.rappForm) (not matrix.synthesizedScrutinees) binder ctor)
          _ -> pure ()

    -- | The clauses that count ('clauseVerdict'), with their resolved
    -- patterns, analysed in two tiers ('literalTiers'); a column the missing
    -- values leave open renders as its input's name. Says whether it reported,
    -- and whether no tier's list fitted under the cap.
    analyseResolvedRows :: PmMatrix -> EntityInfo -> Bool -> [[Pattern Resolved]] -> [(PmMatrixClause, [Pattern Resolved])] -> Check (Bool, Bool, [Int])
    analyseResolvedRows matrix ei leftOut rpatss counted = do
      -- ONE 'VarEnv' spans all rows and columns: the map is keyed by
      -- (scrutinee, constructor), so cross-clause payload variables are
      -- shared (which the nabla reasoning needs) and columns cannot
      -- collide.
      rows <- flip evalStateT Map.empty $
        forM counted \ (cl, rpats) -> do
          gss <- sequence (zipWith desugarPat colScruts rpats)
          pure (concat gss, rowLeaf cl)
      caps <- asks (.listCaps)
      let ctorSets = constructorsInScopeFromEntityInfo ei
          arity = constructorArity ei
          spellings = literalSpellings (concatMap snd counted)
          render uncovered =
            map (map (respellLiterals spellings)) $
            nubOrdOn (map (fmap getUnique)) $
              concatMap
                (\ nabla ->
                   -- per-column expansion, cartesian product across
                   -- columns (the list monad's 'sequence')
                   sequence
                     [ map (renderColumnWildcard scrutR) (expandToPatterns arity scrutR nabla)
                     | scrutR <- colScruts
                     ])
                uncovered
          (verdict, redundantAnyway) = literalTiers caps ctorSets leftOut Nothing render concatMap rows
          -- A redundant leaf is identified by its anno, which is its
          -- clause's head range ('rowLeaf').
          redundantIndices redundant =
            [ i
            | (i, cl) <- zip [0 ..] matrix.clauses
            , isJust cl.headRange
            , any (\ b -> rangeOf b == cl.headRange) redundant
            ]
      case verdict of
        Nothing -> pure (False, True, redundantIndices redundantAnyway)
        Just (missingRows, _, redundant) -> do
          reportMissing matrix (withWaitUntils rpatss missingRows)
          pure (True, False, redundantIndices redundant)

    -- | A synthesized leaf whose only consumed parts are its identity and
    -- its anno (the clause-head range).
    rowLeaf :: PmMatrixClause -> Branch Resolved
    rowLeaf cl =
      MkBranch (mkAnno [mkHoleWithSrcRangeHint cl.headRange])
        (Otherwise emptyAnno)
        (Lit emptyAnno (NumericLit emptyAnno 0))

    -- | The hull of the clause-head ranges: first head's start to last
    -- head's end. If any head range is missing, fall back to the Decide's
    -- own range (real: it spans sig + clause group, 'L4.Parser.decideAnno').
    hullRange :: PmMatrix -> Maybe SrcRange
    hullRange matrix = case traverse (.headRange) matrix.clauses of
      Just rs@(r0 : _) ->
        Just MkSrcRange
          { start = r0.start
          , end = (List.last rs).end
          , length = sum (map (.length) rs)
          , moduleUri = r0.moduleUri
          }
      _ -> rangeOf dec

    -- | A column about which the uncovered nabla has no information renders
    -- as the column's GIVEN name — the language's documented wildcard idiom
    -- (the lexer rejects a bare @_@; a variable reusing the GIVEN name
    -- desugars to nothing) — so the suggested clause is valid, pasteable
    -- L4. Nested wildcards inside applied constructors stay @`_`@.
    --
    -- A group with no GIVEN has no such name: its columns are names the
    -- desugarer made up (@input 1@), which no source can write, so the
    -- column stays @`_`@ like a nested wildcard.
    renderColumnWildcard :: Resolved -> Pattern Resolved -> Pattern Resolved
    renderColumnWildcard scrutR = \ case
      PatVar a v
        | v `sameResolved` underscoreRef
        , Just matrix <- view annPmMatrix (getAnno dec)
        , not matrix.synthesizedScrutinees
        -> PatVar a scrutR
      p -> p

    -- | Mirror of 'L4.Parser.patAlwaysMatchesAs', which the matrix analysis
    -- MUST agree with: a bare pattern that reuses its own column's
    -- GIVEN\/scrutinee name (or the anonymous wildcard) is compiled by the
    -- desugarer as an unconditional match — 'L4.Parser.matchOne'\/'matchLast'
    -- skip the column entirely, emitting no test — EVEN when that name is
    -- also a nullary constructor of the column type. Re-resolving such a
    -- pattern through 'checkPattern' would try constructor resolution first
    -- ('inferPatternApp' before the variable fallback) and mis-read the row
    -- as covering only that one constructor, producing a
    -- 'PatternClausesMissing' warning (and, downstream, a DMN D-PARTIAL
    -- Blocking) that contradicts the shipped runtime semantics of a
    -- runtime-total group. Intercept before resolution and stand in the
    -- wildcard the desugarer actually compiled ('desugarPat' turns 'PatVar'
    -- into no guards). Note the reuse test is against THIS column's
    -- scrutinee only: a bare name matching a DIFFERENT column's GIVEN, or
    -- no GIVEN at all, still resolves normally — exactly as at runtime.
    patIsColumnWildcard :: Resolved -> Pattern Name -> Bool
    patIsColumnWildcard scrutR = \ case
      PatApp _ n [] -> nameToText n == "_" || rawName n == rawName (getName scrutR)
      _ -> False

    -- | Defensive: 'desugarPat' calls 'error' on a PatApp\/PatCons whose
    -- anno lacks 'resolvedInfo' (possible only for a rangeless anno —
    -- 'setAnnResolvedType' is a no-op without a range). Parser-built
    -- patterns always carry ranges, but a crash here would take the IDE
    -- down with it; bail to no-warning instead.
    patternInfoComplete :: Pattern Resolved -> Bool
    patternInfoComplete = \ case
      PatApp a _ ps   -> isJust (view annInfo a) && all patternInfoComplete ps
      PatCons a p1 p2 -> isJust (view annInfo a) && patternInfoComplete p1 && patternInfoComplete p2
      PatVar {}       -> True
      -- an EXACTLY of a value of the input's type is read as a constructor
      -- ('desugarPat'), and needs its info; 'clauseVerdict' checks for it
      PatExpr {}      -> True
      PatLit {}       -> True

-- | Warns about the clauses of a multi-clause group that can never be tried.
--
-- Two sources, each clause reported once:
--
-- * the clauses after one whose every pattern matches anything
--   ('PmMatrix' @catchAll@). The parser knows these for certain, literal
--   patterns or not; they get ONE warning, at the first of them, which says
--   how many follow;
--
-- * the clauses the matrix analysis found redundant ('checkClauseMatrix'):
--   every input they match is matched by a clause above, a repeated number
--   or piece of text included (@h 1@ then @h 1.0@). Found only when the
--   analysis runs (every pattern resolves, no @EXACTLY@ it cannot read);
--   one warning each.
--
-- A redundant clause is unreachable because the group tries its clauses in
-- order and the first match wins, so this is the same finding as a redundant
-- WHEN branch, in the terms the drafter wrote.
-- | One warning for each @\@desc@, @\@export@ or @\@nlg@ written between two
-- clauses of a group, which uses none of them: the parser keeps them on the
-- later clause ('PmMatrixClause' @clauseDescs@ and @clauseNlgs@), for a run
-- that turns out to be overloads ('separateOverloads'), whose definitions do
-- use them. A group's own are those above its first clause, which the parser
-- reads as a plain definition's.
warnLaterClauseAnnotations :: PmMatrix -> Name -> Check ()
warnLaterClauseAnnotations matrix headName =
  for_ (zip [2 ..] (drop 1 matrix.clauses)) \ (k, cl) -> do
    for_ cl.clauseDescs \ d -> for_ (rangeOf d) \ r ->
      addWarning (ClauseAnnotationUnused r headName k (if (Export.parseDescText (getDesc d)).flags.isExport then "@export" else "@desc") hasGiven)
    for_ cl.clauseNlgs \ nlg -> for_ (rangeOf nlg) \ r ->
      addWarning (ClauseAnnotationUnused r headName k "@nlg" hasGiven)
  where
    hasGiven = not matrix.synthesizedScrutinees

warnUnreachableClauses :: PmMatrix -> Name -> [Int] -> Maybe (Int, [Name]) -> Check ()
warnUnreachableClauses matrix headName redundant newNameCatchAll = do
  let n = length matrix.clauses
      headRangeAt i = case drop i matrix.clauses of
        cl : _ -> cl.headRange
        [] -> Nothing
      -- The first clause that matches every input: by its inputs' own names
      -- (the parser's 'PmMatrix' @catchAll@), or by new names, such as a
      -- misspelled value ('checkClauseMatrix').
      firstCatchAll = case (matrix.catchAll, newNameCatchAll) of
        (Just i, Just (j, names)) | j < i -> Just (j, AfterClauseBindingNewName names)
        (Just i, _)                       -> Just (i, AfterClauseMatchingAnything)
        (Nothing, Just (j, names))        -> Just (j, AfterClauseBindingNewName names)
        (Nothing, Nothing)                -> Nothing
      afterCatchAll = case firstCatchAll of
        Just (i, _) | i + 1 < n -> [i + 1 .. n - 1]
        _ -> []
  case (afterCatchAll, firstCatchAll) of
    (firstDead : rest, Just (_, reason)) | Just r <- headRangeAt firstDead ->
      addWarning (PatternClauseUnreachable r headName (reason (length rest)))
    _ -> pure ()
  for_ redundant \ i ->
    unless (i `elem` afterCatchAll) $
      for_ (headRangeAt i) \ r ->
        addWarning (PatternClauseUnreachable r headName CoveredByClausesAbove)

-- | Run, leaving out the warnings it gives; its errors and everything else
-- stay.
withoutWarnings :: Check a -> Check a
withoutWarnings m = MkCheck $ \ path e s ->
  [ (foldr With (Plain a) (filter ((/= SWarn) . severity) diags), s')
  | (w, s') <- runOn path e s m
  , let (diags, a) = runWith w
  ]

-- | We allow the following cases:
--
-- 1. Arguments specified in the appform, but not in GIVEN. This is the same as providing
--    a compatible GIVEN without types for the arguments.
--
-- 2. Arguments specified in the GIVEN, but not in the appform. This is the same as
--    providing compatible arguments in the appform.
--
-- 3. Arguments specified both in the GIVEN and the appform. In this case, the names
--    and order of the arguments must be consistent.
--
-- We do so by reducing the first two cases to the third case and then proceeding.
--
-- TODO: There's something potentially strange here for now.
-- We have a "double binding" occurrence of the argument names. We currently treat
-- the occurrence in the appform as the true binding occurrence, and the other one
-- as a reference to that binding occurrence. But in the second case above, the
-- appform occurrences aren't truly there. This means we'll have the binding occurrence
-- not truly existing in the source program.
--
checkTermAppFormTypeSigConsistency :: AppForm Name -> TypeSig Name -> Check (AppForm Resolved, TypeSig Resolved, [CheckInfo])
checkTermAppFormTypeSigConsistency appForm@(MkAppForm _ _ ns _) (MkTypeSig tann (MkGivenSig gann []) mgiveth) =
  checkTermAppFormTypeSigConsistency'
    appForm
    (MkTypeSig tann (MkGivenSig gann ((\ n -> MkOptionallyTypedName emptyAnno n Nothing Nothing) <$> ns)) mgiveth)
checkTermAppFormTypeSigConsistency (MkAppForm aann n [] maka) tysig@(MkTypeSig _ (MkGivenSig _ otns) _) =
  checkTermAppFormTypeSigConsistency'
    (MkAppForm aann n (clearSourceAnno . getName <$> filter isTerm otns) maka)
    tysig
-- NEW: Handle mixfix patterns where the AppForm contains GIVEN parameters
-- mixed with keywords.
--
-- Case 1: Head is a GIVEN parameter
--   Example: GIVEN a, b; a `plus` b MEANS ...
--   AppForm is [a, plus, b] - restructure to function name: `plus`, args: [a, b]
--
-- Case 2: Head is a keyword, but args contain GIVEN params mixed with keywords
--   Example: GIVEN cond, thenVal, elseVal; `myif` cond `mythen` thenVal `myelse` elseVal MEANS ...
--   AppForm is [myif, cond, mythen, thenVal, myelse, elseVal]
--   Keep head as function name, filter args to only GIVEN params: [cond, thenVal, elseVal]
--
checkTermAppFormTypeSigConsistency appForm@(MkAppForm _ headName args maka) tysig@(MkTypeSig _ (MkGivenSig _ otns) _)
  | isMixfixPatternHeadIsParam appForm tysig =
      -- Case 1: Head is a GIVEN parameter - need to find the real function name
      let
        givenNames = Set.fromList $ map (rawName . getName) (filter isTerm otns)
        allTokens = headName : args

        -- Find the first keyword (non-GIVEN name) to be the function name
        keywords = filter (\n -> not (rawName n `Set.member` givenNames)) allTokens
        params = filter (\n -> rawName n `Set.member` givenNames) allTokens

        -- The function name is the first keyword, with all of them on it
        funcName = case keywords of
          []    -> headName -- fallback, shouldn't happen for valid mixfix
          (k:ks) -> namedByKeywordNames k ks

        -- Restructure: function name as head, params as args
        restructuredAppForm = MkAppForm (getAnno appForm) funcName params maka
      in
        checkTermAppFormTypeSigConsistency' restructuredAppForm tysig
  | isMixfixPatternHeadIsKeyword appForm tysig =
      -- Case 2: Head is a keyword - keep head, but filter args to only GIVEN params
      let
        givenNames = Set.fromList $ map (rawName . getName) (filter isTerm otns)
        params = filter (\n -> rawName n `Set.member` givenNames) args

        keywords = filter (\n -> not (rawName n `Set.member` givenNames)) args

        -- Keep head as function name, with all keywords on it; filter args
        -- to only params
        restructuredAppForm = MkAppForm (getAnno appForm) (namedByKeywordNames headName keywords) params maka
      in
        checkTermAppFormTypeSigConsistency' restructuredAppForm tysig
checkTermAppFormTypeSigConsistency appForm tysig =
  checkTermAppFormTypeSigConsistency' appForm tysig

-- | A mixfix rule's name in its definition, at its first keyword, with its
-- other keywords on it too, hidden: they are its name as much as the first,
-- as on a call of it ('phraseOutcome').
namedByKeywordNames :: Name -> [Name] -> Name
namedByKeywordNames headKeyword others = name
  where
    MkNamedByKeywords name _ =
      namedByKeywords headKeyword keep (written headKeyword <> concatMap written others)
    keep = filter (not . isVisibleElem) (getAnno headKeyword).payload
    written n = filter (\ el -> isVisibleElem el && isJust (preview #_AnnoCsn el)) (getAnno n).payload

-- | Check if an AppForm represents a mixfix pattern where the head is a GIVEN parameter.
isMixfixPatternHeadIsParam :: AppForm Name -> TypeSig Name -> Bool
isMixfixPatternHeadIsParam (MkAppForm _ headName _ _) (MkTypeSig _ (MkGivenSig _ otns) _) =
  let givenNames = Set.fromList $ map (rawName . getName) (filter isTerm otns)
  in rawName headName `Set.member` givenNames

-- | Check if an AppForm represents a mixfix pattern where the head is a keyword
-- but args contain a mix of GIVEN params and keywords.
isMixfixPatternHeadIsKeyword :: AppForm Name -> TypeSig Name -> Bool
isMixfixPatternHeadIsKeyword (MkAppForm _ headName args _) (MkTypeSig _ (MkGivenSig _ otns) _) =
  let
    givenNames = Set.fromList $ map (rawName . getName) (filter isTerm otns)
    headIsKeyword = not (rawName headName `Set.member` givenNames)
    -- Check if args contain both GIVEN params and non-GIVEN keywords
    hasParams = any (\n -> rawName n `Set.member` givenNames) args
    hasKeywords = any (\n -> not (rawName n `Set.member` givenNames)) args
  in
    headIsKeyword && hasParams && hasKeywords

isTerm :: OptionallyTypedName Name -> Bool
isTerm (MkOptionallyTypedName _ _ (Just (Type _)) _) = False
isTerm _                                           = True

-- | Handles the third case described in 'checkTermAppFormTypeSigConsistency'.
checkTermAppFormTypeSigConsistency' :: AppForm Name -> TypeSig Name -> Check (AppForm Resolved, TypeSig Resolved, [CheckInfo])
checkTermAppFormTypeSigConsistency' (MkAppForm aann n ns maka) (MkTypeSig tann (MkGivenSig gann otns) mgiveth) = do
  rn <- def n
  (rns, rotns, extends) <- ensureNameConsistency ns otns
  extendKnownMany extends $ do
    rmgiveth <- traverse inferGiveth mgiveth
    rmaka <- traverse (inferAka rn) maka
    pure (MkAppForm aann rn rns rmaka, MkTypeSig tann (MkGivenSig gann rotns) rmgiveth, extends)

-- | This is like 'checkTermAppFormTypeSigConsistency', but for definitions that are a part of types.
--
-- For types, we generally allow only type arguments to appear in a type signature.
--
-- We still allow the following cases:
--
-- 1. Arguments specified in the appform, but not in GIVEN.
--
-- 2. Arguments specified in the GIVEN, but not in the appform.
--
-- 3. Arguments specified both in the GIVEN and the appform. In this case, the names
--    and order of the arguments must be consistent.
--
-- We do so by reducing the first two cases to the third case and then proceeding.
--
checkTypeAppFormTypeSigConsistency :: AppForm Name -> TypeSig Name -> Check (AppForm Resolved, TypeSig Resolved)
checkTypeAppFormTypeSigConsistency appForm@(MkAppForm _ _ ns _) (MkTypeSig tann (MkGivenSig gann []) mgiveth) =
  checkTypeAppFormTypeSigConsistency'
    appForm
    (MkTypeSig tann (MkGivenSig gann ((\ n -> MkOptionallyTypedName emptyAnno n (Just (Type emptyAnno)) Nothing) <$> ns)) mgiveth)
checkTypeAppFormTypeSigConsistency (MkAppForm aann n [] maka) tysig@(MkTypeSig _ (MkGivenSig _ otns) _) =
  checkTypeAppFormTypeSigConsistency'
    (MkAppForm aann n (clearSourceAnno . getName <$> otns) maka)
    tysig
checkTypeAppFormTypeSigConsistency appForm tysig =
  checkTypeAppFormTypeSigConsistency' appForm tysig

-- | Handles the third case described in 'checkTypeAppFormTypeSigConsistency'.
checkTypeAppFormTypeSigConsistency' :: AppForm Name -> TypeSig Name -> Check (AppForm Resolved, TypeSig Resolved)
checkTypeAppFormTypeSigConsistency' (MkAppForm aann n ns maka) (MkTypeSig tann (MkGivenSig gann otns) mgiveth) = do
  rn <- def n
  (rns, rotns, extends) <- ensureTypeNameConsistency ns otns
  extendKnownMany extends do
    rmgiveth <- traverse inferTypeGiveth mgiveth
    rmaka <- traverse (inferAka rn) maka
    pure (MkAppForm aann rn rns rmaka, MkTypeSig tann (MkGivenSig gann rotns) rmgiveth)

inferGiveth :: GivethSig Name -> Check (GivethSig Resolved)
inferGiveth (MkGivethSig ann t) = do
  rt <- inferType t
  pure (MkGivethSig ann rt)

inferTypeGiveth :: GivethSig Name -> Check (GivethSig Resolved)
inferTypeGiveth (MkGivethSig ann (Type tann)) = do
  pure (MkGivethSig ann (Type tann))
inferTypeGiveth (MkGivethSig ann t) =
  errorContext (WhileCheckingType t) $ do
    rt <- inferType t
    addError (IllegalTypeInKindSignature rt)
    pure (MkGivethSig ann rt)

-- | Checks that the names are consistent, and resolve the 'OptionallyTypedName's.
--
-- Note that the list of 'OptionallyTypedName's can contain both type variables and
-- term variables. The consistency here is only with respect to term variables.
-- The type variables are considered defining occurrences that can be used in the
-- types of subsequent names.
--
ensureNameConsistency :: [Name] -> [OptionallyTypedName Name] -> Check ([Resolved], [OptionallyTypedName Resolved], [CheckInfo])
ensureNameConsistency [] [] = pure ([], [], [])
ensureNameConsistency ns (MkOptionallyTypedName ann n (Just (Type tann)) mTypically : otns) = do
  rn <- def n
  extendKnown (makeKnown rn KnownTypeVariable) do
    rTypically <- rejectTypicallyOnType n mTypically
    (rns, rotns, extends) <- ensureNameConsistency ns otns
    pure (rns, MkOptionallyTypedName ann rn (Just (Type tann)) rTypically : rotns, makeKnown rn KnownTypeVariable : extends)
ensureNameConsistency (n : ns) (otn : otns)
  | rawName n == rawName (getName otn) = do
      rn <- def n
      rotn <- mkref rn otn
      (rns, rotns, extends) <- ensureNameConsistency ns otns
      pure (rn : rns, rotn : rotns, extends)
  | otherwise = do
      addError (InconsistentNameInAppForm n (Just (getName otn)))
      addError (InconsistentNameInSignature (getName otn) (Just n))
      rn <- def n
      rotn <- mkref rn otn -- questionable, will point to wrong name!
      (rns, rotns, extends) <- ensureNameConsistency ns otns
      pure (rn : rns, rotn : rotns, extends)
ensureNameConsistency (n : ns) [] = do
  addError (InconsistentNameInAppForm n Nothing)
  rn <- def n
  (rns, _, extends) <- ensureNameConsistency ns []
  pure (rn : rns, [], extends)
ensureNameConsistency [] (MkOptionallyTypedName ann n mt mTypically : otns) = do
  addError (InconsistentNameInSignature n Nothing)
  rn <- def n
  rmt <- traverse inferType mt
  rTypically <- checkTypicallyOpt n rmt mTypically
  (_, rotns, extends) <- ensureNameConsistency [] otns
  pure ([], MkOptionallyTypedName ann rn rmt rTypically : rotns, extends)

-- | Checks that the names are consistent, and resolve the 'OptionallyTypedName's.
--
-- Note that the list of 'OptionallyTypedName's can in principle contain both
-- type variables and term variables, but term variables are not permitted here.
--
ensureTypeNameConsistency :: [Name] -> [OptionallyTypedName Name] -> Check ([Resolved], [OptionallyTypedName Resolved], [CheckInfo])
ensureTypeNameConsistency [] [] = pure ([], [], [])
ensureTypeNameConsistency (n : ns) (MkOptionallyTypedName ann n' (Just (Type tann)) mTypically : otns)
  | rawName n == rawName n' = do
  rn <- def n
  rn' <- ref n' rn
  rTypically <- rejectTypicallyOnType n' mTypically
  (rns, rotns, extends) <- ensureTypeNameConsistency ns otns
  pure (rn : rns, MkOptionallyTypedName ann rn' (Just (Type tann)) rTypically : rotns, extends)
ensureTypeNameConsistency (n : ns) (MkOptionallyTypedName ann n' Nothing mTypically : otns)
  | rawName n == rawName n' = do
  rn <- def n
  rn' <- ref n' rn
  rTypically <- rejectTypicallyOnType n' mTypically
  (rns, rotns, extends) <- ensureTypeNameConsistency ns otns
  pure (rn : rns, MkOptionallyTypedName ann rn' Nothing rTypically : rotns, extends)
ensureTypeNameConsistency (n : ns) (otn : otns) = do
  addError (InconsistentNameInAppForm n (Just (getName otn)))
  addError (InconsistentNameInSignature (getName otn) (Just n))
  rn <- def n
  rotn <- mkref rn otn -- questionable, will point to wrong name!
  (rns, rotns, extends) <- ensureTypeNameConsistency ns otns
  pure (rn : rns, rotn : rotns, extends)
ensureTypeNameConsistency (n : ns) [] = do
  addError (InconsistentNameInAppForm n Nothing)
  rn <- def n
  (rns, _, extends) <- ensureNameConsistency ns []
  pure (rn : rns, [], extends)
ensureTypeNameConsistency [] (MkOptionallyTypedName ann n mt mTypically : otns) = do
  addError (InconsistentNameInSignature n Nothing)
  rn <- def n
  rmt <- traverse inferType mt
  rTypically <- checkTypicallyOpt n rmt mTypically
  (_, rotns, extends) <- ensureNameConsistency [] otns
  pure ([], MkOptionallyTypedName ann rn rmt rTypically : rotns, extends)

mkref :: Resolved -> OptionallyTypedName Name -> Check (OptionallyTypedName Resolved)
mkref r (MkOptionallyTypedName ann n mt mTypically) = do
  rn <- ref n r
  rmt <- traverse inferType mt
  rTypically <- checkTypicallyOpt n rmt mTypically
  reportTypicallyRemoved TypicallyOnInput Nothing ann n mTypically
  pure (MkOptionallyTypedName ann rn rmt rTypically)

appFormType :: AppForm Resolved -> Type' Resolved
appFormType (MkAppForm _ann n args _maka) = app n (tyvar <$> args)

-- | We do not make the names known, even though they are defining occurrences,
-- because we do not have any information about what the names are supposed to be.
--
inferAka :: Resolved -> Aka Name -> Check (Aka Resolved)
inferAka r (MkAka ann ns) = do
  rns <- traverse (defAka r) ns
  pure (MkAka ann rns)

inferTypeDecl :: AppForm Resolved -> TypeDecl Name -> Check (TypeDecl Resolved, [CheckInfo])
inferTypeDecl rappForm (EnumDecl ann conDecls) = do
  let
    td rcs = EnumDecl ann rcs
  ensureDistinct NonDistinctConstructors (getName <$> conDecls)
  (rconDecls, extends) <- unzip <$> traverse (inferConDecl rappForm) conDecls
  pure (td rconDecls, concat extends)
inferTypeDecl rappForm (RecordDecl ann _mcon tns) = do
  -- we currently do not allow the user to specify their own constructor name
  -- a record declaration is just a special case of an enum declaration.
  --
  -- We KEEP the source anno on the synthesized constructor Name so the
  -- constructor's defining occurrence shares a 'SrcRange' with the type's.
  -- Without this, 'buildReferenceMapping' would drop the constructor Def
  -- (rangeOf returns Nothing for a cleared anno) and a cursor on
  -- @DECLARE Foo HAS …@ would only find the *type*-position uses
  -- (@IS A Foo@, @GIVETH A Foo@) — never the constructor-position uses
  -- (@Foo WITH …@). Sharing the range lets both uniques surface at the
  -- same interval and a rename can reach every site at once.
  (MkConDecl _ mrcon rtns, extend) <- inferConDecl rappForm (MkConDecl ann (getOriginal (view appFormHead rappForm)) tns)
  let
    td = RecordDecl ann (Just mrcon) rtns
  pure (td, extend)
inferTypeDecl _rappForm (SynonymDecl ann t) = do
  rt <- inferType t
  let
    td = SynonymDecl ann rt
  pure (td, [])
inferTypeDecl _rappForm (OpaqueDecl ann) =
  -- Nothing to check and nothing to bring into scope: no constructors, no
  -- fields. The type name itself was published by 'inferTypeName'.
  pure (OpaqueDecl ann, [])

inferTypeName :: AppForm Resolved -> TypeDecl Name -> Check CheckInfo
inferTypeName rappForm (EnumDecl _ann _conDecls) = do
  let
    rs = appFormHeads rappForm
    kt = KnownType (kindOfAppForm rappForm) (view appFormArgs rappForm) Nothing
  pure $ makeKnownMany rs kt
inferTypeName rappForm (RecordDecl _ann _mcon _tns) = do
  let
    rs = appFormHeads rappForm
    kt = KnownType (kindOfAppForm rappForm) (view appFormArgs rappForm) Nothing
  pure $ makeKnownMany rs kt
inferTypeName rappForm (SynonymDecl _ann _t) = do
  let
    rs = appFormHeads rappForm
    -- The 'Nothing' is wrong here, however, we can only insert it, once
    -- we are fully typechecking the 'SynonymDecl'.
    kt = KnownType (kindOfAppForm rappForm) (view appFormArgs rappForm) Nothing
  pure $ makeKnownMany rs kt
inferTypeName rappForm (OpaqueDecl _ann) = do
  let
    rs = appFormHeads rappForm
    -- Deliberately the SAME entity 'scanTyDeclAssume' makes for
    -- @ASSUME T IS A TYPE@: a 'KnownType' with no expansion, and no
    -- constructor terms ever published for it. Every consumer that asks
    -- "is this a nominal type with no body" already answers yes for both.
    kt = KnownType (kindOfAppForm rappForm) (view appFormArgs rappForm) Nothing
  pure $ makeKnownMany rs kt

inferTypeNameAndSynonym :: AppForm Resolved -> Maybe (Type' Name) -> Check CheckInfo
inferTypeNameAndSynonym rappForm Nothing = do
  let
    rs = appFormHeads rappForm
    kt = KnownType (kindOfAppForm rappForm) (view appFormArgs rappForm) Nothing
  pure $ makeKnownMany rs kt
inferTypeNameAndSynonym rappForm (Just t) = do
  let
    rs = appFormHeads rappForm
  rt <- inferType t
  -- A synonym in a cycle is stripped of this body afterwards, once every
  -- body is resolved: 'quarantineResolvedSynonymCycles'.
  pure $ makeKnownMany rs (KnownType (kindOfAppForm rappForm) (view appFormArgs rappForm) (Just rt))

inferConDecl :: AppForm Resolved -> ConDecl Name -> Check (ConDecl Resolved, [CheckInfo])
inferConDecl rappForm (MkConDecl ann n tns) = do
  ensureDistinct NonDistinctSelectors (getName <$> tns)
  dn <- def n
  (rtns, extends) <- unzip <$> traverse (inferSelector rappForm) tns
  let
    conType = forall' (view appFormArgs rappForm) (fun (typedNameOptionallyNamedType <$> rtns) (appFormType rappForm))
    conInfo = KnownTerm conType Constructor

  -- Data constructors are section-qualifiable too, so that @`Section`.yes@
  -- names the constructor exactly as @`Section`.someValue@ names a value (#921).
  -- Aliases only: see 'addQualifiedAliases' for why this must not also record a
  -- section path for the constructor.
  conCheckInfo <- addQualifiedAliases (makeKnown dn conInfo)

  condecl <- extendKnownMany (conCheckInfo : concat extends) do
    -- See Note [Adding type information to all binders]
    MkConDecl ann
      <$> resolvedType dn
      <*> traverse (traverse resolvedType) rtns
  pure (condecl, conCheckInfo : concat extends)

typedNameOptionallyNamedType :: TypedName n -> OptionallyNamedType n
typedNameOptionallyNamedType (MkTypedName _ n t _ _) = MkOptionallyNamedType emptyAnno (Just n) t

-- | Type-check a TYPICALLY default value against the declared type of its binder.
--
-- The checked default is kept where a site that leaves the binder out reads it
-- ('functionInputDefaults', 'recordInputDefaults') and where discharge and the
-- JSON decoders do (TYPICALLY-ONE-BEHAVIOUR-SPEC.md).
--
-- A default naming something that is not in scope is reported once, as that,
-- where every name of the module is in scope ('checkTypicallyIn', for a record's
-- fields): 'OutOfScope' is no literal, and saying so as well was a second,
-- misleading error about a name the first one had already explained (p10 of the
-- spec). A rule's input is checked when its signature is scanned, before the
-- definitions after it are in scope, so there a name that does not resolve may
-- be a definition of this very file, and the default gets "must be a literal"
-- (HAIRCUT, 2026-10-12) with its hint as well.
checkTypically :: Name -> Type' Resolved -> Maybe (Expr Name) -> Check (Maybe (Expr Resolved))
checkTypically = checkTypicallyIn False

-- | 'checkTypically', told whether every name of the module is in scope where
-- the default is checked: only then is a name that does not resolve known to be
-- defined nowhere, and reported as that alone.
checkTypicallyIn :: Bool -> Name -> Type' Resolved -> Maybe (Expr Name) -> Check (Maybe (Expr Resolved))
checkTypicallyIn scopeIsComplete n ty = traverse $ \ e -> do
  re <- checkExprExact (ExpectTypicallyValueContext n) e ty
  literal <- isTypicallyLiteral re
  unless (literal || (scopeIsComplete && unresolved re)) $ addError (TypicallyValueNotALiteral n)
  pure re
 where
  unresolved = \ case
    App _ OutOfScope {} _ -> True
    _                     -> False

-- | TYPICALLY values must be literals (compile-time constants): number or
-- string literals, or nullary constructors (TRUE, FALSE, NOTHING, enum
-- constructors).
isTypicallyLiteral :: Expr Resolved -> Check Bool
isTypicallyLiteral = \ case
  Lit {} -> pure True
  App _ r [] -> do
    mce <- getEntityInfo r
    pure $ case mce of
      Just (KnownTerm _ Constructor) -> True
      _ -> False
  _ -> pure False

-- | As 'checkTypically', but for binders whose declared type may be absent
-- (or be the TYPE kind marker). A default can only be soundly checked against
-- a concrete declared type; when none is available we reject the default with
-- 'TypicallyRequiresType' rather than checking it against a throwaway variable
-- disconnected from the binder's real (later-inferred) type.
checkTypicallyOpt :: Name -> Maybe (Type' Resolved) -> Maybe (Expr Name) -> Check (Maybe (Expr Resolved))
checkTypicallyOpt _ _ Nothing = pure Nothing
checkTypicallyOpt n mty mTypically =
  case mty of
    Just ty | not (isKindMarker ty) -> checkTypically n ty mTypically
    _ -> Nothing <$ addError (TypicallyRequiresType n)
  where
    isKindMarker (Type _) = True
    isKindMarker _        = False

-- | TYPICALLY defaults are meaningless on a TYPE variable / type binder. We
-- always drop the value, and additionally report an error if one was written.
rejectTypicallyOnType :: Name -> Maybe (Expr Name) -> Check (Maybe (Expr Resolved))
rejectTypicallyOnType _ Nothing  = pure Nothing
rejectTypicallyOnType n (Just _) = Nothing <$ addError (TypicallyOnTypeVariable n)

inferSelector :: AppForm Resolved -> TypedName Name -> Check (TypedName Resolved, [CheckInfo])
inferSelector rappForm (MkTypedName ann n t _mTypically _mMeans) = do
  rt <- inferType t
  -- The field's TYPICALLY is checked in phase 4, by 'checkFieldDefaults':
  -- here no constructor is in scope yet, so an enum default cannot resolve.
  let rTypically = Nothing
  dn <- def n
  let selectorInfo = KnownTerm (forall' (view appFormArgs rappForm) (fun_ [appFormType rappForm] rt)) Selector
  -- Record @desc annotation for LSP hover
  case ann ^. annDesc of
    Just desc -> for_ (rangeOf dn) $ \srcRange ->
      addDescForSrcRange srcRange (getDesc desc)
    Nothing -> pure ()
  -- Note: computed fields (MEANS clause) are desugared before type checking,
  -- so _mExpr is always Nothing here. We pass Nothing in the output.
  -- Record selectors are section-qualifiable for the same reason constructors
  -- are (#921): @`Section`.w@ must name the field wherever @w@ would. Aliases
  -- only, as for constructors (see 'addQualifiedAliases').
  selCheckInfo <- addQualifiedAliases (makeKnown dn selectorInfo)
  pure (MkTypedName ann dn rt rTypically Nothing, [selCheckInfo])

-- | Infers / checks a type to be of kind TYPE.
inferType :: Type' Name -> Check (Type' Resolved)
inferType g = softprune $ do
  errorContext (WhileCheckingType g) $ case g of
    Type ann -> pure (Type ann)
    TyApp ann n ts -> do
      (rn, kind) <- resolveType n
      -- A name that failed to resolve has no kind to count the arguments
      -- against: 'resolveType' hands back kind 0 for it so that checking can
      -- go on, and comparing the arguments with that would report "expected 0
      -- arguments" for a type that takes two. The failure has been reported.
      unless (isOutOfScope rn) $ checkKind kind ts
      rts <- traverse inferType ts
      pure (TyApp ann rn rts)
    Fun ann onts t -> do
      ronts <- traverse inferFunArg onts
      rt <- inferType t
      pure (Fun ann ronts rt)
    Forall ann ns t -> do
      ensureDistinct NonDistinctQuantifiers ns
      dns <- traverse def ns
      (rdns, rt) <- extendKnownMany (fmap (flip makeKnown KnownTypeVariable) dns) do
        rt <- inferType t
        -- See Note [Adding type information to all binders]
        rdns <- traverse resolvedType dns
        pure (rdns, rt)
      pure (Forall ann rdns rt)
    InfVar ann prefix i -> pure (InfVar ann prefix i)
--    ParenType ann t -> do
--      rt <- inferType t
--      pure (ParenType ann rt)

inferFunArg :: OptionallyNamedType Name -> Check (OptionallyNamedType Resolved)
inferFunArg (MkOptionallyNamedType ann mn t) = do
  rmn <- traverse def mn
  rt <- inferType t
  pure (MkOptionallyNamedType ann rmn rt)

checkKind :: Kind -> [Type' Name] -> Check ()
checkKind kind xs
  | length xs == kind = pure ()
  | otherwise         = addError (KindError kind xs)

resolveType :: Name -> Check (Resolved, Kind)
resolveType n = do
  options <- lookupRawNameInEnvironment (rawName n)
  -- Lexical scoping for type names: same nearest-enclosing-section preference
  -- as 'resolveTerm''. Types and terms scope identically.
  current <- asks (.sectionStack)
  curUri  <- asks (.moduleUri)
  locals  <- asks (.localBindings)
  paths <- use #sectionPaths
  let viable = mapMaybe proc options
      -- In-scope local type variables take absolute priority over section /
      -- top-level / imported type bindings of the same name (see 'resolveTerm'').
      candidates =
        case [ c | c@(_, u, _) <- viable, u `Set.member` locals ] of
          []            -> viable
          localsInScope -> localsInScope
  case selectByProximityPerType curUri current paths candidates of
    [] -> do
      let kind = 0
      n' <- setAnnResolvedKind kind n
      rn <- outOfScope n' (Type emptyAnno)
      pure (rn, kind)
    [x] -> x
    xs -> choose xs <|> do
      let kind = 0
      n' <- setAnnResolvedKind kind n
      xs' <- sequenceA xs
      rn <- ambiguousType n' xs'
      pure (rn, kind)
  where
    -- Group by kind so that same-kinded type bindings shadow lexically while
    -- differently-kinded ones remain available for resolution.
    proc :: (Unique, Name, CheckEntity) -> Maybe (Kind, Unique, Check (Resolved, Kind))
    proc (u, o, KnownTypeVariable)       =
      let
        kind = 0
      in Just . (kind, u,) $ do
        n' <- setAnnResolvedKind kind n
        pure (Ref n' u o, kind)
    proc (u, o, KnownType kind _ _)      = Just . (kind, u,) $ do
      n' <- setAnnResolvedKind kind n
      pure (Ref n' u o, kind)
    proc _                               = Nothing

kindOfAppForm :: AppForm n -> Kind
kindOfAppForm (MkAppForm _ann _n args _maka) =
  length args

-- | We bring the args into scope, but not the entity itself, not even for the purpose
-- of recursive types. The reason is that e.g. type synonyms cannot be recursive, and
-- that we therefore do not have sufficient info yet.
--
inferTypeAppForm' :: AppForm Resolved -> TypeSig Resolved -> Check CheckInfo
inferTypeAppForm' rappForm _tysig = do
  let rs = appFormHeads rappForm
  let args = view appFormArgs rappForm
  ensureDistinct NonDistinctTypeAppForm (getName <$> (rs <> args)) -- should we do this earlier?
  pure $ makeKnownMany args KnownTypeVariable

-- | This happens after consistency checking which is in turn already doing part of
-- name resolution, so this takes a resolved appform. We do the environment handling
-- here.
inferTermAppForm :: AppForm Resolved -> TypeSig Resolved -> Check (CheckEntity, Type' Resolved, Type' Resolved, [CheckInfo])
inferTermAppForm rappForm tysig = do
  let rs = appFormHeads rappForm
  let args = view appFormArgs rappForm
  ensureDistinct NonDistinctTermAppForm (getName <$> (rs <> args)) -- should we do this earlier?
  (rt, result, extend) <- typeSigType tysig
  let termInfo = KnownTerm rt Computable
  pure (termInfo, rt, result, extend)

-- | Infer a GIVEN that occurs as part of a lambda expression.
inferLamGivens :: GivenSig Name -> Check (GivenSig Resolved, [Type' Resolved], [CheckInfo])
inferLamGivens (MkGivenSig ann otns) = do
  (rotns, rargts, extends) <- unzip3 <$> traverse inferOptionallyTypedName otns
  pure (MkGivenSig ann rotns, rargts, concat extends)
  where
    -- TODO: there is unfortunate overlap between this and optionallyTypedNameType,
    -- but perhaps it's ok ...
    inferOptionallyTypedName :: OptionallyTypedName Name -> Check (OptionallyTypedName Resolved, Type' Resolved, [CheckInfo])
    inferOptionallyTypedName (MkOptionallyTypedName ann' n Nothing mTypically) = do
      rn <- def n
      v <- fresh (rawName n)
      rTypically <- checkTypically n v mTypically
      reportTypicallyRemoved TypicallyOnLambdaInput Nothing ann' n mTypically
      recordDescForParam ann' rn
      pure (MkOptionallyTypedName ann' rn (Just v) rTypically, v, [makeKnown rn (KnownTerm v Local)])
    inferOptionallyTypedName (MkOptionallyTypedName ann' n (Just t) mTypically) = do
      rn <- def n
      rt <- inferType t
      rTypically <- checkTypically n rt mTypically
      reportTypicallyRemoved TypicallyOnLambdaInput Nothing ann' n mTypically
      recordDescForParam ann' rn
      pure (MkOptionallyTypedName ann' rn (Just rt) rTypically, rt, [makeKnown rn (KnownTerm rt Local)])

    -- | Record @desc annotation for a parameter in the descMap for LSP hover
    recordDescForParam :: Anno -> Resolved -> Check ()
    recordDescForParam paramAnno resolved =
      case paramAnno ^. annDesc of
        Just desc -> for_ (rangeOf resolved) $ \srcRange ->
          addDescForSrcRange srcRange (getDesc desc)
        Nothing -> pure ()

-- | Turn a type signature into a type, introducing inference variables for
-- unknown types. Also returns the result type.
-- Also returns terms to be brought into scope locally for the arguments.
--
-- Returns a quantified type if type arguments are involved.
--
-- TODO: It's possibly weird that we add the names to the scope in here.
--
typeSigType :: TypeSig Resolved -> Check (Type' Resolved, Type' Resolved, [CheckInfo])
typeSigType (MkTypeSig _ (MkGivenSig _ otns) mgiveth) = do
  let (tyvars, others) = partitionEithers (isQuantifier <$> otns)
  -- Record @desc annotations for LSP hover (must iterate over original otns to get annotations)
  traverse_ recordDescForTypedName otns
  ronts <- traverse mkOptionallyNamedType others
  rt <- extendKnownMany (foldMap proc ronts) $
    maybeGivethType mgiveth
  pure (forall' tyvars (fun ronts rt), rt, foldMap proc ronts)
  where
    mkOptionallyNamedType :: (Resolved, Maybe (Type' Resolved)) -> Check (OptionallyNamedType Resolved)
    mkOptionallyNamedType (n, Nothing) = do
      v <- fresh (rawName (getName n))
      pure (MkOptionallyNamedType emptyAnno (Just n) v)
    mkOptionallyNamedType (n, Just t)  = do
      pure (MkOptionallyNamedType emptyAnno (Just n) t)

    proc :: OptionallyNamedType Resolved -> [CheckInfo]
    proc (MkOptionallyNamedType _ Nothing  _) = [] -- should not happen
    proc (MkOptionallyNamedType _ (Just n) t) =
      [makeKnown n (KnownTerm t Local)]

isQuantifier :: OptionallyTypedName Resolved -> Either Resolved (Resolved, Maybe (Type' Resolved))
isQuantifier (MkOptionallyTypedName _ n (Just (Type _)) _) = Left n
isQuantifier (MkOptionallyTypedName _ n mt              _) = Right (n, mt)

-- | Record @desc annotation for a parameter in the descMap for LSP hover
recordDescForTypedName :: OptionallyTypedName Resolved -> Check ()
recordDescForTypedName (MkOptionallyTypedName ann n _ _) =
  case ann ^. annDesc of
    Just desc -> for_ (rangeOf n) $ \srcRange ->
      addDescForSrcRange srcRange (getDesc desc)
    Nothing -> pure ()

maybeGivethType :: Maybe (GivethSig Resolved) -> Check (Type' Resolved)
maybeGivethType Nothing                  = fresh (NormalName "r") -- we have no obvious prefix?
maybeGivethType (Just (MkGivethSig _ t)) = pure t -- type is already resolved

ensureDistinct :: NonDistinctContext -> [Name] -> Check ()
ensureDistinct ndc ns = do
  let
    dups = filter ((>= 2) . length) (groupOn rawName (sortOn rawName ns))
  unless (null dups) $
    addError (NonDistinctError ndc dups)

-- | 'softprune' for the check of an expression against a type: the outcomes
-- that nothing after it can tell apart are merged ('softpruneAlike').
--
-- What the callers of 'checkExpr' do with the expression it returns is, with
-- two exceptions, to embed it in a larger one, and that is all the merge
-- allows for: it compares only what 'headKey' reads off it.
--
-- * A caller that reads the head of it ('checkTypically', the party of
--   'checkDeonton', 'inferEvent') calls 'checkExprExact', whose outcomes are
--   never merged.
--
-- * 'inferDecide' records the body of a nullary definition in
--   'CheckState.constBodies', and 'performerOfExpr' reads it back by name.
--   A @WHERE@ or @LET@ local is checked while the rest of the enclosing
--   definition, which reads it, is still part of the search. That reader looks
--   at the head of a body, the names of its arguments and, for a named
--   construction, the order the checker recorded, and 'headKey' is made of
--   those, so two outcomes with the same key are read back the same. The callee
--   of a call is not in the key, and never was: two overloads that agree on
--   every argument are merged, and the performer is read from the one kept.
softpruneExpr :: Check (Expr Resolved) -> Check (Expr Resolved)
softpruneExpr = softpruneAlike headKey

-- | What anything that reads the value a 'checkExpr' returns can tell it
-- apart by, other than by embedding it in a larger expression: the key of
-- 'softpruneAlike'. It is what 'performerOfExpr' reads of a value that is
-- recorded in 'CheckState.constBodies', down to the 'Unique' of a bare name, or
-- of each argument that is one ('argHead'); and whether the value is a literal.
headKey :: Expr Resolved -> ExprHead
headKey = \ case
  App _ f []           -> HeadName (getUnique f)
  App _ _ args@(_ : _) -> HeadApplied (map (fmap getUnique . argHead) args)
  -- Both orders of a named application, the declared one the checker recorded
  -- and the one it was written in: a constructor's fields are read by name and
  -- a rule's inputs by the recorded order.
  AppNamed _ _ nes mo  ->
    HeadApplied (map (fmap getUnique . argHead)
                     (declaredOrderArgs nes mo ++ [ a | MkNamedExpr _ _ a <- nes ]))
  Update _ base nes _  ->
    HeadUpdated (headKey base) [ (u, getUnique <$> argHead v) | (u, v) <- writtenFields nes ]
  Lit {}               -> HeadLiteral
  _                    -> HeadOther

-- | What 'headKey' tells expressions apart by.
data ExprHead
  = HeadLiteral
  | HeadName Unique
  | HeadApplied [Maybe Unique]
  | HeadUpdated ExprHead [(Unique, Maybe Unique)]
  | HeadOther
  deriving stock (Eq, Ord, Show)

checkExpr :: ExpectationContext -> Expr Name -> Type' Resolved -> Check (Expr Resolved)
checkExpr = checkExprWith softpruneExpr

-- | 'checkExpr' for a caller that reads the expression it returns: where two
-- meanings of a name both check, both outcomes are kept, as 'softprune' keeps them.
checkExprExact :: ExpectationContext -> Expr Name -> Type' Resolved -> Check (Expr Resolved)
checkExprExact = checkExprWith softprune

checkExprWith
  :: (Check (Expr Resolved) -> Check (Expr Resolved))
  -> ExpectationContext -> Expr Name -> Type' Resolved -> Check (Expr Resolved)
checkExprWith pr ec (IfThenElse ann e1 e2 e3) t = pr $ do
  re <- checkIfThenElse ec ann e1 e2 e3 t
  setAnnResolvedType t Nothing re
checkExprWith pr ec c@(Consider ann e branches) t = pr $ errorContext (WhileCheckingExpression c) $ do
  re <- checkConsider ec ann e branches t
  setAnnResolvedType t Nothing re
-- checkExpr (ParenExpr ann e) t = do
--   re <- checkExpr e t
--   pure (ParenExpr ann re)
checkExprWith pr ec (Where ann e ds) t = pr $ do
  let
    preScanDecl = mapMaybeM scanTyDeclLocalDecl
    scanDecl = mapMaybeM inferTyDeclLocalDecl
    scanFuns = mapMaybeM scanFunSigLocalDecl

  (rds, extends, mixfixAdds, defaultsAdds) <- withScanTypeAndSigEnvironment preScanDecl scanDecl scanFuns ds \rdecides -> do
    (rds, extends) <- unzip <$> traverse (firstM nlgLocalDecl <=< inferLocalDecl) ds
    pure (rds, extends, buildMixfixRegistry rdecides, functionInputDefaults Map.empty rdecides)
  re <- withExtraInputDefaults defaultsAdds $ withExtraMixfix mixfixAdds do
    let knownExtends = dedupCheckInfos (concat extends)
    re <- extendKnownMany knownExtends do
      re <- checkExpr ec e t
      -- We have to immediately resolve 'Nlg' annotations, as 'ds'
      -- brings new bindings into scope.
      nlgExpr re
    pure re
  setAnnResolvedType t Nothing (Where ann re rds)
checkExprWith pr ec (LetIn ann ds e) t
  | any isClausesBinding ds = pr $ checkClausesLet ec ann ds e t
checkExprWith pr ec (LetIn ann ds e) t = pr $ do
  refuseLetOverFileName ds
  let
    preScanDecl = mapMaybeM scanTyDeclLocalDecl
    scanDecl = mapMaybeM inferTyDeclLocalDecl
    scanFuns = mapMaybeM scanFunSigLocalDecl

  (rds, extends, mixfixAdds, defaultsAdds) <- withScanTypeAndSigEnvironment preScanDecl scanDecl scanFuns ds \rdecides -> do
    (rds, extends) <- unzip <$> traverse (firstM nlgLocalDecl <=< inferLocalDecl) ds
    pure (rds, extends, buildMixfixRegistry rdecides, functionInputDefaults Map.empty rdecides)
  re <- withExtraInputDefaults defaultsAdds $ withExtraMixfix mixfixAdds $
    extendKnownMany (dedupCheckInfos (concat extends)) do
      re <- checkExpr ec e t
      nlgExpr re
  setAnnResolvedType t Nothing (LetIn ann rds re)
-- A BREACH checked against a KNOWN deontic type unifies with it FIRST, so
-- that its BY expression is read against the rule's party type (see
-- 'checkBreachParty'): inferring it with a fresh party type and unifying
-- afterwards would decide the list-versus-party reading before the party type
-- was known. A LEST/HENCE, the operand of a RAND/ROR under a GIVETH (via the
-- two clauses below), and a top-level @x MEANS BREACH BY …@ under a GIVETH
-- all arrive here.
checkExprWith pr ec e@(Breach ann mParty mReason) t = pr $ errorContext (WhileCheckingExpression e) do
  partyT <- fresh (NormalName "party")
  actionT <- fresh (NormalName "action")
  expect ec t (contract partyT actionT)
  mParty' <- traverse (checkBreachParty partyT) mParty
  mReason' <- traverse (\r -> checkExpr ExpectBreachReasonContext r string) mReason
  setAnnResolvedType t Nothing (Breach ann mParty' mReason')
-- A RAND\/ROR checked against a KNOWN deontic type likewise unifies with it
-- FIRST and then checks both operands against it, so that a @BREACH BY <list>@
-- in EITHER operand sees the rule's party type. Inferring the compound (as
-- 'inferExpr' must, when nothing says its type) checks the left operand
-- under a fresh party type, which the left operand's own shape then fixes for
-- the right — and a @BREACH BY <list>@ on the LEFT cannot fix it
-- ('checkBreachParty' refuses it there). Without these two clauses a
-- @GIVETH A DEONTIC …@ never reached the operands, and the refusal's advice
-- ("give the definition a signature") was false for a rule that had one
-- (adversarial pass of 2026-09-15, round 2, R2-TC-1).
checkExprWith pr ec e@(RAnd ann e1 e2) t = pr $ errorContext (WhileCheckingExpression e) do
  re <- checkRegulativeBinOp ec "RAND" RAnd InertCtxAnd ann e1 e2 t
  setAnnResolvedType t Nothing re
checkExprWith pr ec e@(ROr ann e1 e2) t = pr $ errorContext (WhileCheckingExpression e) do
  re <- checkRegulativeBinOp ec "ROR" ROr InertCtxOr ann e1 e2 t
  setAnnResolvedType t Nothing re
checkExprWith pr ec e t = pr $ errorContext (WhileCheckingExpression e) do
  (re, rt) <- inferExprGiven (Just t) e
  expect ec t rt
  -- Store the expected type in the annotation so it's available during evaluation
  setAnnResolvedType t Nothing re

-- | @BREACH BY e@ takes a party or a LIST of parties (R-T3,
-- EVERY-EACH-QUANTIFIER-SPEC §6.1, built 2026-09-15). The expression is
-- inferred first and its type read back: a @LIST OF t@ unifies its ELEMENT
-- type with the breach's party type, anything else is the party itself. This
-- is deliberately not a nondeterministic 'choose' between the two readings:
-- a party whose type is still an inference variable would then leave both
-- branches viable and report an ambiguity where there was none.
--
-- The machine cannot see which reading was taken — no mark is left on the
-- syntax — and reads a LIST value as several parties. So the one case where
-- the two readings collide is settled HERE, by rewriting: when the party type
-- is ITSELF the list type @e@ has (both fully known, so this is a structural
-- comparison, not a unification), the drafter named ONE party whose value is
-- a list — @DEONTIC (LIST OF Person) Action@ with @BREACH BY ps@ — and @e@ is
-- wrapped as the one-element list @LIST e@, which the machine walks into
-- exactly that one party. The wrap is idempotent under re-check (the printed
-- @LIST (LIST …)@ takes the element reading, whose element type is the
-- party type) and invisible to exactprint, which prints the parsed tree.
-- Restored 2026-09-15 by the adversarial pass; the first build gave this
-- case up.
--
-- That decision needs the party type, and a @BREACH@ reached by INFERENCE —
-- a top-level @x MEANS BREACH BY …@ with no @GIVETH@, or the LEFT operand of
-- a @RAND@\/@ROR@ that has none (with one, 'checkRegulativeBinOp' pushes the
-- @GIVETH@'s type into both operands first) — arrives with a fresh one. Reading the list
-- as several parties there would PIN the party type to the element type and
-- fail later, at the use site, with a @HENCE@ or @AND@ mismatch that names
-- the wrong place (and the same rule would pass with its operands swapped:
-- measured by the adversarial pass of 2026-09-15, round 2, R2-TC-1). So a
-- LIST after @BY@ under a party type that is not yet known is REFUSED here,
-- at the @BREACH@, with the two ways to fix it ('BreachByListNeedsPartyType');
-- the party type is left for the use site to fix, so that one cause is one
-- error. Deferring the decision to the end of the module instead (record the
-- breach, decide once the substitution is final, rewrite the tree) would
-- accept those shapes; it needs a post-check rewrite pass the checker does
-- not have, and is recorded in the spec (§6.1.1) as the fuller fix, not built.
--
-- A list LITERAL with nobody in it (@EMPTY@, or @LIST@ with no elements) is
-- refused here, loudly: a breach blames at least one party, and the literal
-- is decidable at check time. A computed list that turns out empty is
-- refused when the rule runs ('emptyBreachByRefusal' in the machine).
--
-- A mismatch under the element reading is reported with the LIST's own type
-- as the given type, because the range the error carries is the whole list
-- expression (R2-TC-2): the message's prefix says that a list's elements
-- must be the party type.
checkBreachParty :: Type' Resolved -> Expr Name -> Check (Expr Resolved)
checkBreachParty partyT p = errorContext (WhileCheckingExpression p) do
  partyT' <- applySubst partyT
  (rp, pt) <- inferExpr p
  let emptyLiteral = isEmptyListLiteral rp
  when emptyLiteral $ addError (EmptyBreachBy p)
  pt' <- applySubst pt
  let ground t = not (hasInfVarKey (typeKey t))
  case pt' of
    TyApp _ n [elemT] | getUnique n == getUnique listRef ->
      if ground partyT' && ground pt' && typeKey partyT' == typeKey pt'
        then do
          -- the party type IS this list type: one party, wrapped (see above)
          rp' <- setAnnResolvedType pt' Nothing rp
          pure (List emptyAnno [rp'])
        else if not (ground partyT') && not emptyLiteral
          then do
            -- the reading cannot be decided yet: refuse at the BREACH (see
            -- above) and leave the party type for the use site to fix
            addError (BreachByListNeedsPartyType p)
            setAnnResolvedType pt' Nothing rp
          else do
            -- several parties, one per element
            b <- unify partyT elemT
            unless b $ addError (TypeMismatch ExpectBreachPartyContext partyT pt')
            setAnnResolvedType pt' Nothing rp
    _ -> do
      expect ExpectBreachPartyContext partyT pt'
      setAnnResolvedType pt' Nothing rp
  where
    -- @LIST@ with no elements, or the builtin @EMPTY@ (a nullary constructor)
    isEmptyListLiteral = \ case
      List _ []  -> True
      Var _ r    -> getUnique r == emptyUnique
      App _ r [] -> getUnique r == emptyUnique
      _          -> False

checkIfThenElse :: ExpectationContext -> Anno -> Expr Name -> Expr Name -> Expr Name -> Type' Resolved -> Check (Expr Resolved)
checkIfThenElse ec ann e1 e2 e3 t = do
  e1' <- checkExpr ExpectIfConditionContext e1 boolean
  e2' <- checkExpr ec e2 t
  e3' <- checkExpr ec e3 t
  pure (IfThenElse ann e1' e2' e3')

checkMultiWayIf :: Anno -> [GuardedExpr Name] -> Expr Name -> Type' Resolved -> Check (Expr Resolved)
checkMultiWayIf ann es e t = do
  es' <- for es \(MkGuardedExpr ann' c f) -> do
    c' <- checkExpr ExpectIfConditionContext c boolean
    f' <- checkExpr ExpectIfBranchesContext f t
    pure $ MkGuardedExpr ann' c' f'
  e' <- checkExpr ExpectIfBranchesContext e t
  pure (MultiWayIf ann es' e')

-- | The type of a regulative rule, and the rule checked.
--
-- Where the rule is checked against a type, as the body of a function with a
-- @GIVETH@ is, the action type that the type says the rule has goes to the
-- head of the action ('givenActionType'), and not only to the check that
-- follows the rule. An action of a type with a type parameter is the case that
-- needs it: in @DEONTIC Actor (Act OF NUMBER)@ the field of an @Act OF a@ is a
-- @NUMBER@ when the arguments are read, and not an @a@ that nothing has
-- settled, so a name there that is refused as a function can be kept as the
-- name of its placeholder ('inferPatternAt').
--
-- The party and the action of the rule stay fresh variables, so that what the
-- rule's type does not fit is reported as it is where this is not done: by the
-- check that follows the rule.
inferRegulative :: Maybe (Type' Resolved) -> Anno -> Deonton Name -> Check (Expr Resolved, Type' Resolved)
inferRegulative expected ann (MkDeonton ann'' subj e2 mo me3 mu mj me4 me5) = do
  party <- fresh (NormalName "party")
  action <- fresh (NormalName "action")
  given <- givenActionType expected
  ob <- checkDeonton ann'' subj e2 mo me3 mj me4 me5 party action given
  untilR <- traverse (checkEnding party action given Nothing) mu
  pure (Regulative ann ob {until = fst <$> untilR}, contract party action)

-- | A part of a contract and the lines that end it (UNTIL-SPEC). The lines are read
-- where the part is, and what follows an ending is read as a @HENCE@ of the act that
-- brings it: it sees what that act bound, and @THE JOIN@ in it is the ending.
inferEnded :: Maybe (Type' Resolved) -> Anno -> [Ending Name] -> Expr Name -> Maybe (Expr Name) -> Check (Expr Resolved, Type' Resolved)
inferEnded expected ann ends part next = do
  party <- fresh (NormalName "party")
  action <- fresh (NormalName "action")
  given <- givenActionType expected
  let t = contract party action
  givenContractType expected t
  let expires = or [ True | EndsOnDay {} <- ends ]
  partR <- local (\ env -> if expires then env { toALastDay = Just True } else env) (checkExpr ExpectEndedPartContext part t)
  -- the parser lets a shared HENCE stand only under a single line
  endsR <- traverse (checkEnding party action given next) ends
  pure (Ended ann (map fst endsR) partR (asum (map snd endsR)), t)

-- | One line that ends a part, and what follows it: its own @HENCE@, and the one
-- under the part where there is only this line.
checkEnding
  :: Type' Resolved -> Type' Resolved -> Maybe (Type' Resolved) -> Maybe (Expr Name) -> Ending Name
  -> Check (Ending Resolved, Maybe (Expr Resolved))
checkEnding partyT actionT given shared = \ case
  EndsUpon ann acts next -> do
    checked <- traverse (checkEndingAct partyT actionT given) acts
    let dated = all (isJust . (.due) . fst) checked
        inNext k = case checked of
          [(_, bound)] -> extendKnownBound bound k
          _ -> local (\ env -> env { heldBackBinders = [ (r, HeldBackEndings) | (_, bound) <- checked, ci <- bound, r <- ci.names ] <> env.heldBackBinders }) k
    nextR <- traverse (inNext . follows dated) next
    sharedR <- traverse (inNext . follows dated) shared
    pure (EndsUpon ann (map fst checked) nextR, sharedR)
  EndsOnDay ann day notice back next -> do
    noticeR <- traverse (checkEndingAct partyT actionT given) notice
    let onNotice :: Check a -> Check a
        onNotice = maybe id (extendKnownBound . snd) noticeR
        -- with a notice the day is worked out when it is given, as a HENCE is
        dayScope = case noticeR of
          Just (n, _) -> onNotice . afterAct (isJust n.due)
          Nothing     -> ownSlots
    dayR <- dayScope (checkLastDay day)
    backR <- onNotice (traverse (checkEndingAct partyT actionT given) back)
    nextR <- traverse (onNotice . follows False) next
    sharedR <- traverse (onNotice . follows False) shared
    pure (EndsOnDay ann dayR (fst <$> noticeR) (fst <$> backR) nextR, sharedR)
  where
    follows dated e = afterAct dated (checkExpr ExpectRegulativeFollowupContext e (contract partyT actionT))
    afterAct dated = local \ env -> env { enclosingObligation = Just (MkEnclosingObligation InHence dated DMay True), onJoinLine = False }

-- | An act in an ending line, with the names it binds. It is read as the act of a
-- permission is: a name in scope has to match, and any other is bound.
checkEndingAct :: Type' Resolved -> Type' Resolved -> Maybe (Type' Resolved) -> EndingAct Name -> Check (EndingAct Resolved, [CheckInfo])
checkEndingAct partyT actionT given (MkEndingAct ann who action opens due) = do
  whoR <- case who of
    OneParty pann e -> OneParty pann <$> ownSlots (checkExprExact ExpectRegulativePartyContext e partyT)
    AnyParty pann   -> pure (AnyParty pann)
  ((actionR, bound), _) <- alikeAsOne snd do
    checked@(actionR, bound) <- ownSlots (checkAction action actionT given)
    checkPartyActionAgreement partyT actionT
    forM_ [ e | OneParty _ e <- [whoR] ] \ partyR ->
      checkRegulativeActorAgreement partyT partyR (actionReadOfPattern actionR.action)
    (checked,) <$> boundKey bound
  opensR <- ownSlots (traverse checkOpening opens)
  dueR <- ownSlots (traverse (checkDeadline ActDeadline) due)
  checkWindowNotEmpty opens due
  pure (MkEndingAct ann whoR actionR opensR dueR, bound)

checkLastDay :: LastDay Name -> Check (LastDay Resolved)
checkLastDay day = case day of
  OnDay ann e       -> OnDay ann <$> oneOf e [number, date]
  AfterLength ann e -> do
    eR <- oneOf e [number, period]
    checkWrittenCount EdgeAfter eR
    pure (AfterLength ann eR)
  where
    oneOf e ts = softprune $ errorContext (WhileCheckingExpression e) do
      (re, rt) <- inferExpr e
      let accept t = do { ok <- unify t rt; if ok then pure t else empty }
      t <- foldr (orElse . accept) (number <$ addError (LastDayNotADay day rt)) ts
      setAnnResolvedType t Nothing re


-- | The party type and the action type of a contract type, as the type stands
-- now, through type synonyms; 'Nothing' for any type that is not the type of a
-- contract.
contractPartsNow :: Type' Resolved -> Check (Maybe (Type' Resolved, Type' Resolved))
contractPartsNow t = do
  t' <- expandHeadNow t
  pure case t' of
    TyApp _ c [party, action] | getUnique c == getUnique contractRef -> Just (party, action)
    _                                                                -> Nothing

-- | The party type and the action type that the type a rule is expected to
-- have gives it, if that type is the type of a contract and its action has in it
-- neither a function nor a type variable of the rule.
--
-- It is not given where the action holds a function. A pinned value is refused
-- where the place it fills holds a function, and for an action whose type has
-- a parameter that place is known only when the parameter is, so giving the
-- type would refuse rules that are not refused now: a @DEONTIC Actor (Act OF
-- (FUNCTION FROM NUMBER TO NUMBER))@ whose action pins a name defined further
-- down the file. What is refused is not changed here.
--
-- It is not given where the action holds a type variable of the rule
-- (@GIVEN a IS A TYPE@ and @Act OF a@) either. A field of that type is settled
-- by what the rule's type says, and a name refused as a function would be kept
-- as a placeholder of the type variable, which draws an error of its own where
-- the name is used again; the rule is read as it is where the type is not given.
givenContractParts :: Maybe (Type' Resolved) -> Check (Maybe (Type' Resolved, Type' Resolved))
givenContractParts Nothing = pure Nothing
givenContractParts (Just t) = do
  parts <- contractPartsNow t
  case parts of
    Nothing                -> pure Nothing
    Just (party, action) -> do
      holdsFunction <- holdsFunctionNow action
      holdsVariable <- mentionsTypeVariableNow action
      pure (if holdsFunction || holdsVariable then Nothing else Just (party, action))

-- | The action type that the type a rule is expected to have gives it, as the
-- head of its action is read against it ('checkActionPattern'): see
-- 'givenContractParts'.
givenActionType :: Maybe (Type' Resolved) -> Check (Maybe (Type' Resolved))
givenActionType expected = fmap snd <$> givenContractParts expected

-- | Unify a type that is to be the type of a contract, made of fresh
-- variables, with the type the expression is expected to have, before the
-- expression is read, for a @BRANCH@, whose branches are checked against that
-- type as the follow-up of a @HENCE@ is. It is done only where the expected
-- type is the type of a contract
-- that 'givenContractParts' gives, and all or nothing ('unifyOrLeaveAlone'),
-- so that any other type is left to the check that follows the expression and
-- reports it, once, as it is where this is not done.
givenContractType :: Maybe (Type' Resolved) -> Type' Resolved -> Check ()
givenContractType expected t = do
  parts <- givenContractParts expected
  for_ parts \ (party, action) -> void (unifyOrLeaveAlone t (contract party action))

checkDeonton
  :: Anno -> Subject Name -> RAction Name
  -> Maybe (Opening Name) -> Maybe (Deadline Name) -> Maybe (Join Name) -> Maybe (Expr Name) -> Maybe (Expr Name)
  -> Type' Resolved -> Type' Resolved -> Maybe (Type' Resolved) -> Check (Deonton Resolved)
checkDeonton ann subject action opens due mjoin hence lest partyT actionT given = do
  expires <- asks (.toALastDay)
  unless (expires == Just True) (warnLestWithoutDeadline ann subject action.modal opens due mjoin lest)
  case subject of
    Party sann party -> do
      partyR <- ownSlots $ checkExprExact ExpectRegulativePartyContext party partyT
      -- A join says when a cast's continuation fires; one PARTY is not a cast.
      forM_ mjoin (addError . JoinWithoutEvery)
      joinR <- ownSlots $ traverse checkJoin mjoin
      (actionR, opensR, dueR, henceR, lestR) <-
        checkDeontonBody (Just partyR) partyT actionT given action opens due (hasJoinDeadline mjoin) False hence lest
      pure (MkDeonton ann (Party sann partyR) actionR opensR dueR Nothing joinR henceR lestR)
    Every sann mCast v mRoll mFilter -> do
      -- EVERY-EACH-QUANTIFIER-SPEC §2.1/§2.4: the bound variable has the
      -- contract's party type (from @GIVETH DEONTIC Party Action@, or inferred
      -- from the action and the events) and scopes over the WHO filter, the
      -- action, the ACT's deadline, HENCE and LEST. The cast, when given, is a
      -- constructor of that party type (value-actor encoding: @Tenant@ is a
      -- constructor of @Actor@, not a type).
      mCastInfo <- traverse (checkQuantifierCast partyT) mCast
      let mCastR     = fst <$> mCastInfo
          mCastFields = (,) <$> mCast <*> (snd <$> mCastInfo)
      -- R-Q1 (RULED 2026-09-07): under a quantifier the join line is
      -- mandatory whenever there is a continuation. No default: a barrier
      -- default would silently reverse today's single-party @MAY … HENCE@.
      case (mjoin, hence <|> lest) of
        (Nothing, Just k) -> addError (ContinuationWithoutJoin k)
        _                 -> pure ()
      -- BOTH of the next two are DELIBERATELY outside the 'extendKnown' below,
      -- for the same reason: they are read ONCE FOR THE WHOLE GROUP, before
      -- there is any member to speak of, so neither may depend on one.
      --
      --   * a join line's WITHIN bounds the WHOLE group (R-T2) —
      --     @ONCE ALL HAVE WITHIN graceOf t@ would be a different deadline per
      --     member, which is not a deadline on the whole;
      --   * the IN roll is the list the group is DRAWN FROM (§11.0.2), so
      --     @EVERY Tenant t IN (peersOf t)@ would have to know its own answer.
      --
      -- Keeping @v@ out of scope rejects both. Under the older inferred form
      -- the same circularity CANNOT be caught here, because the filter does
      -- bind @v@ (legitimately, for every other conjunct), so it stays a
      -- run-time refusal there ('L4.EvaluateLazy.Machine.circularRollRefusal').
      -- Writing the roll after IN is therefore the spelling that gets the
      -- earlier, cheaper diagnostic.
      --
      -- TWO measured limits, both shared by the roll and the join line, both
      -- stated on doc/reference/regulative/EVERY.md and in spec §11.0.2:
      --
      --   * the rejection arrives as the generic "could not find a definition
      --     for t", which then prints the type it inferred for @t@ — poor
      --     wording for a deliberate restriction (2026-09-07, and unchanged
      --     for the roll on 2026-09-08). A dedicated diagnostic is not built,
      --     and the two positions should get one together.
      --   * it rejects an UNBOUND name, not "the member". A top-level
      --     @t MEANS carol@ in the same module makes @IN (peersOf t)@ resolve
      --     @t@ to that binding and check clean — one spelling, two meanings.
      --     This is ordinary lexical scoping; @ONCE ALL HAVE WITHIN t@ has the
      --     same hole and had it before the roll existed (measured against the
      --     03af495f binary, 2026-09-08). Closing it needs a rule that a name
      --     merely SPELLED like the member is an error here whatever else is
      --     in scope, which is a language change covering both positions.

      -- The join line is one of the EVERY's own slots ('joinLineEnv' binds
      -- THE ARMING there); the roll and the filter are not: the roll call
      -- reads them in the EVERY's environment, before any member is armed,
      -- so they inherit whatever the EVERY is written in (refusal 8).
      joinR <- ownSlots $ traverse checkJoin mjoin
      mRollR <- traverse (\e -> checkExpr ExpectQuantifierRollContext e (list partyT)) mRoll
      rv <- def v
      rv' <- setAnnResolvedTypeOfResolved partyT (Just Local) rv
      extendKnown (makeKnown rv (KnownTerm partyT Local)) do
        filterR <- traverse (checkQuantifierFilter mCastFields v) mFilter
        -- The performer/actor agreement check ('checkRegulativeActorAgreement')
        -- is silent for a computed party (actors-and-actions.md §7); a bound
        -- variable is one, so it is not run here. Nor is it run at run time:
        -- the machine checks that the EVENT's party is the member
        -- ('Contract8'), which is a different question from whether the
        -- ACTION's own actor field names the performer. Writing
        -- @MUST Sign t@ is what ties the two together, and nothing enforces
        -- it — stated on doc/reference/regulative/EVERY.md.
        --
        -- The quantifier's variable @v@ is a lexical local, so under R1
        -- ('checkActionPattern') @MUST Sign t@ /is/ the reference to the
        -- member: the name resolves, so it cannot be a fresh binder. That is
        -- why 'QuantifierVariableRebound' — which used to refuse this very
        -- spelling and tell the author to write @Sign (EXACTLY t)@ — is
        -- retired (R4). Its message would now be false.
        (actionR, opensR, dueR, henceR, lestR) <-
          checkDeontonBody Nothing partyT actionT given action opens due (hasJoinDeadline mjoin) (joinsAtOnce mjoin) hence lest
        pure (MkDeonton ann (Every sann mCastR rv' mRollR filterR) actionR opensR dueR Nothing joinR henceR lestR)

-- | smucclaw/l4-ide#1097: a @LEST@ that nothing can reach. For @MUST@, @DO@
-- and @MAY@ the only way into the @LEST@ is the deadline passing, so with no
-- deadline the @LEST@ is dead text, most often a forgotten @WITHIN@.
--
-- The condition is the evaluator's, read in "L4.EvaluateLazy.Machine":
--
--   * A single obligation with no closing edge skips the timing step
--     altogether ('scrutinizeDue', its @Left Nothing@ arm), so 'Contract5',
--     the only frame that sends a @MUST@, @DO@ or @MAY@ to its @LEST@, never
--     runs. An @AFTER@ alone opens a window and never closes it, so it does
--     not count: the early act is passed over, not failed.
--   * A member of an @EVERY@ expires by the act's @WITHIN@ or @BEFORE@, else
--     by the @WITHIN@ on EITHER join line ('memberDue', 'joinDue'), so a
--     deadline on the @ONCE@ or @UPON EACH@ line counts. A barrier's state
--     deadline ('barrierStateMissed') and an empty roll's join both need the
--     @ONCE@ line's @WITHIN@, which already counts.
--   * A @MUST NOT@ reaches its @LEST@ when the forbidden act is performed
--     ('Contract10'), deadline or not, so it never draws this.
--   * An @EVERY@ with a @LEST@ and no join line does not draw it either: it is
--     already an error ('ContinuationWithoutJoin', R-Q1), which asks for the
--     line a deadline could go on, and the rule cannot run until it is
--     written. Once it is, a rule still without a deadline draws this
--     (decided by Claude 2026-11-25, pending Meng's review).
--
-- This is the same rule as 'hasDeadline' in 'checkDeontonBody', and as the
-- state graph's "unreachable: no WITHIN" caption
-- ('L4.StateGraph.lestArmWording' over 'L4.StateGraph.memberDeadline'), which
-- reads a @BEFORE@ as a deadline too.
--
-- The warning covers @DO@ and @MAY@ as well as the @MUST@ the issue names,
-- because their @LEST@ is reached the same way (decided by Claude 2026-11-25,
-- pending Meng's review).
warnLestWithoutDeadline
  :: Anno -> Subject Name -> DeonticModal -> Maybe (Opening Name) -> Maybe (Deadline Name) -> Maybe (Join Name)
  -> Maybe (Expr Name) -> Check ()
warnLestWithoutDeadline ann subject modal opens due mjoin = \ case
  Just lestExpr
    | reachedOnlyByDeadline modal
    , isNothing due
    , not (hasJoinDeadline mjoin)
    , not (quantified && isNothing mjoin)
    -> addWarning $ LestWithoutDeadline MkLestWithoutDeadlineInfo
         { range = lestKeywordRange ann <|> rangeOf lestExpr
         , modal
         , quantified
         , opens = isJust opens
         }
  _ -> pure ()
  where
    quantified = case subject of
      Every {} -> True
      Party {} -> False
    -- no wildcard, so a new modal has to say how its LEST is reached
    reachedOnlyByDeadline = \ case
      DMust    -> True
      DDo      -> True
      DMay     -> True
      DMustNot -> False

-- | The @LEST@ keyword of a deonton, read off the deonton's own concrete
-- syntax: a nested rule's @LEST@ is in that rule's own annotation, so this
-- finds only this rule's.
lestKeywordRange :: Anno -> Maybe SrcRange
lestKeywordRange ann =
  listToMaybe
    [ t.range
    | AnnoCsn _ cluster <- ann.payload
    , t <- allClusterTokens cluster
    , t.payload == Lexer.TKeywords Lexer.TKLest
    ]

-- | The @ONCE@ line: its threshold carries no expression in phase 1; its
-- @WITHIN@ bounds the joined state and is a NUMBER like the act's (R-T2).
checkJoin :: Join Name -> Check (Join Resolved)
checkJoin = \ case
  JoinOnce jann th mdue -> do
    let thR = case th of AllHave a -> AllHave a
    JoinOnce jann thR <$> checkJoinDeadline mdue
  JoinUpon jann ue mdue ->
    JoinUpon jann ue <$> checkJoinDeadline mdue
  where
    checkJoinDeadline = traverse (checkDeadline JoinLineDeadline)

-- | Does the join line make a barrier, @ONCE ALL HAVE@? Its @HENCE@ runs once
-- for the whole group, and not once for each member as an @UPON EACH@'s does.
joinsAtOnce :: Maybe (Join Name) -> Bool
joinsAtOnce = \ case
  Just (JoinOnce {}) -> True
  _                  -> False

-- | Does the join line carry a @WITHIN@? Under a barrier that is the group's
-- deadline, and it is what @THE DEADLINE@ in the barrier's continuation
-- names when it is written (see 'checkAnchor').
hasJoinDeadline :: Maybe (Join Name) -> Bool
hasJoinDeadline = \ case
  Just (JoinOnce _ _ (Just _)) -> True
  Just (JoinUpon _ _ (Just _)) -> True
  _                            -> False

-- | The two positions a @WITHIN@ can sit in. The duration's type mismatch is
-- worded per position ('ExpectRegulativeDeadlineContext',
-- 'ExpectJoinDeadlineContext'), and the lifecycle anchors mean different
-- things in the two (see 'checkAnchor').
data DeadlinePosition = ActDeadline | JoinLineDeadline

-- | The closing edge (EVERY-EACH-QUANTIFIER-SPEC §5.1.2, R-X5, type-directed):
--
--   * @WITHIN d [OF anchor]@ (§5.1.1, R-Q7A\/B\/C; built 2026-09-15): the
--     duration is a NUMBER in either position; the anchor, when written, is
--     one of the three lifecycle positions or an expression. A DATE after
--     @WITHIN@ is the ordinary mismatch, whose wording then names @BEFORE@
--     ('prettyTypeMismatch').
--   * @BEFORE date@ (built 2026-09-16): the instant is a DATE; a NUMBER
--     there is the mismatch whose wording names @WITHIN@. Act position only:
--     on a join line it is refused by name ('BeforeOnJoinLine') — the barrier
--     does not lower a DATE there, and saying so beats an internal error.
--
-- Time Units U1 (option B): on the act, the duration may also be a
-- @PERIOD@, a calendar period a library defines. The NUMBER reading is tried
-- first, so a duration whose type is not yet known is still taken as a
-- NUMBER; then the PERIOD reading; and when neither holds, the NUMBER reading
-- once more, so that the mismatch reported is the one reported before
-- periods existed, word for word ('orElseKeepAll' backtracks the whole state,
-- and keeps the candidates that failed beside the ones that did not, so that a
-- name defined twice is reported as that, legalese/l4-ide#1350). A
-- join line's @WITHIN@ takes a NUMBER only: the barrier's lowering has no
-- period case.
checkDeadline :: DeadlinePosition -> Deadline Name -> Check (Deadline Resolved)
checkDeadline pos = onLine . \ case
  MkDeadline dann d ma -> do
    dR <- case pos of
      ActDeadline ->
        -- A name with two meanings that both check is ambiguous, in one way,
        -- whichever of them the rest of the check runs on: the outcomes of
        -- it that leave the state alike are one outcome, as they are for any
        -- expression ('softpruneAlike'), whatever the names they resolved
        -- to, since the deadline is read by nothing that could tell them
        -- apart. Kept apart, a chain of n obligations with such a deadline
        -- each ran the rest of the chain three times, and cost 20 GB at ten
        -- (legalese/l4-ide#1350).
        softpruneAlike (const ()) $
          checkExpr (durationCtx ma) d number
            `orElseKeepAll` checkExpr (durationCtx ma) d period
            `orElseKeepAll` checkExpr (durationCtx ma) d number
      JoinLineDeadline -> checkExpr (durationCtx ma) d number
    maR <- traverse (checkAnchor EdgeWithin pos) ma
    checkWrittenCount EdgeWithin dR
    pure (MkDeadline dann dR maR)
  edge@(MkBefore dann e) -> do
    case pos of
      JoinLineDeadline -> addError (BeforeOnJoinLine edge)
      ActDeadline      -> pure ()
    eR <- checkExpr ExpectBeforeInstantContext e date
    pure (MkBefore dann eR)
  where
    -- An anchored deadline's duration is everything before OF, and inside
    -- an unbracketed duration OF is never application ('L4.Parser.deadline',
    -- @ofIsAnchor@). The commonest way to get a non-NUMBER there is to have
    -- meant @f OF x@ as a call, so a mismatch next to an anchor says so; the
    -- unanchored wording is kept for the unanchored form (its goldens hold).
    durationCtx ma = case (pos, ma) of
      (_, Just _)              -> ExpectAnchoredDurationContext
      (ActDeadline, Nothing)      -> ExpectRegulativeDeadlineContext
      (JoinLineDeadline, Nothing) -> ExpectJoinDeadlineContext
    -- a lifecycle VALUE anywhere in a join line's WITHIN is refused as the
    -- bare anchor there is ('checkLifecycle', refusal 3)
    onLine = case pos of
      JoinLineDeadline -> local \ env -> env { onJoinLine = True }
      ActDeadline      -> id

-- | The opening edge, @AFTER d [OF anchor]@ \/ @AFTER date@
-- (EVERY-EACH-QUANTIFIER-SPEC §5.1.2, R-X5; built 2026-09-16). The offset
-- is inferred and read back, as the anchor expression is ('checkAnchor'):
-- a NUMBER is a duration and may carry an anchor; a DATE is the instant
-- itself and an anchor on it is refused ('AbsoluteEdgeAnchored'); anything
-- else is refused naming both ('OpeningNotAnInstant'). The choice is biased
-- the same way: an offset of a not-yet-known type is taken as a NUMBER.
-- Act position only — the join line takes no @AFTER@ — so the anchor is
-- checked in the act position. Time Units U1: a @PERIOD@ is a duration too,
-- tried after a NUMBER, so the bias holds; the refusal's wording, which
-- names a NUMBER and a DATE, is unchanged.
checkOpening :: Opening Name -> Check (Opening Resolved)
checkOpening (MkOpening oann d ma) = do
  (dR, dT) <- softprune $ errorContext (WhileCheckingExpression d) do
    (re, rt) <- inferExpr d
    t <- accept number rt `orElse` accept period rt `orElse` accept date rt `orElse` (number <$ addError (OpeningNotAnInstant d rt))
    re' <- setAnnResolvedType t Nothing re
    pure (re', t)
  maR <- traverse (checkAnchor EdgeAfter ActDeadline) ma
  when (plainTypeEq dT date) $ forM_ ma (addError . AbsoluteEdgeAnchored)
  checkWrittenCount EdgeAfter dR
  pure (MkOpening oann dR maR)
  where
    accept :: Type' Resolved -> Type' Resolved -> Check (Type' Resolved)
    accept t rt = do
      ok <- unify t rt
      if ok then pure t else empty

-- | The count of an edge's duration, when the edge writes it out: a number
-- (@AFTER -3@, @WITHIN 30@), or the one number given to a period word of the
-- periods library (@WITHIN 2 months@). With the word, in the library's own
-- spelling of it (@months@, @month@, @weeks@, @day@, @calendar days@, …). A
-- count that is computed (@AFTER (0 MINUS 3)@, a name) is none of these, and
-- no check can read it. The number itself is given beside the word, for the
-- range of an error.
--
-- The word is the one the library's definition has, found by where the
-- function was defined and not by how the call is spelled: a function of one's
-- own that is also called @months@ is not the library's, and counts what its
-- author says it counts.
writtenCount :: Expr Resolved -> Maybe (Maybe Text, Expr Resolved, Rational)
writtenCount = \ case
  e | Just r <- written e -> Just (Nothing, e, r)
  App _ f [e] | Just r <- written e -> (\w -> (Just w, e, r)) <$> libraryPeriodWord f
  AppNamed _ f [MkNamedExpr _ _ e] _ | Just r <- written e -> (\w -> (Just w, e, r)) <$> libraryPeriodWord f
  _ -> Nothing
  where
    -- a number, or a percentage of one (@150% months@ is a month and a half)
    written = \ case
      Lit _ (NumericLit _ r) -> Just r
      Percent _ (Lit _ (NumericLit _ r)) -> Just (r / 100)
      _ -> Nothing
    -- 'libraryFile', not a file name: a module of the author's own that is
    -- called @periods.l4@ is not the library (decided by Claude 2026-12-29,
    -- pending Meng's review; the library read from a place 'libraryFile' does
    -- not know keeps the refusal at run time, in @periods.l4@).
    libraryPeriodWord f = do
      word <- Text.stripPrefix "_ " (unqualifiedNameToText (getOriginal f))
      guard (word `elem` map fst periodWords)
      guard (libraryFile (getUnique f).moduleUri == Just "periods.l4")
      pure word

-- | Card A8 (EVERY-EACH-QUANTIFIER-SPEC §2.6, ruled 2026-09-21): a negative
-- count written out after @AFTER@ or @WITHIN@ is refused, on both edges; and
-- card U5 (DATE-LIBRARY-SPEC R-D3, option A, ruled 2026-12-02): a count of
-- months or years that is not a whole number is refused. A count that is
-- worked out is not read here: the periods library refuses a fractional one
-- when the contract runs (legalese/l4-ide#1573).
--
-- Card A8 speaks of the two edges of a window; the count after @EXPIRES AFTER@
-- is held to it as well, a term that ends before it begins being the same slip
-- (decided by Claude 2026-12-29, pending Meng's review).
checkWrittenCount :: EdgeWord -> Expr Resolved -> Check ()
checkWrittenCount edge e = case writtenCount e of
  Just (word, count, r)
    | r < 0 -> addError (NegativeWindowOffset edge count r)
    | Just w <- word, w `elem` ["months", "month", "years", "year"], denominator r /= 1 ->
        addError (NonWholePeriodCount count w r)
  _ -> pure ()

-- | The empty-window check (EVERY-EACH-QUANTIFIER-SPEC §5.1.2.2, RULED
-- 2026-09-16): it applies ONLY to the explicitly anchored closing edge.
-- Bare @AFTER d1 WITHIN d2@ re-anchors — the window is @[a+d1, a+d1+d2]@ —
-- and can never be empty. @AFTER d1 WITHIN d2 OF anchor@ closes before it
-- opens when @d1 > d2@ and the @AFTER@ opens no earlier than @d1@ after
-- that same anchor: a check error when both offsets are literals (here), a
-- run-time note otherwise ('L4.EvaluateLazy.Machine', @Contract5@).
--
-- When the @AFTER@ names an anchor, the two share an origin exactly when
-- they name the same lifecycle noun, bare or bracketed — @OF THE JOIN@ and
-- @OF (THE JOIN)@ are one noun ('lifecyclePointOfAnchor'). When the
-- @AFTER@ is bare it counts from the continuation's default origin — the arming at top level, the
-- join under @HENCE@, the failure time under @LEST@ (spec §5.1, §5.2) —
-- which is NOT whatever the @WITHIN@ names. The comparison is made only
-- where that origin is the @WITHIN@'s anchor or later, so that @d1 > d2@
-- really does close the window before it opens:
--
--   * @OF THE ARMING@: everywhere — the arming precedes every default
--     origin, so the window opens at @arming + d1@ or later and closes at
--     @arming + d2@;
--   * @OF THE JOIN@ under @HENCE@: the join IS the default origin;
--   * @OF THE DEADLINE@ under the @LEST@ of a @MUST@\/@DO@\/@MAY@: the
--     missed deadline IS the failure time. Under a @SHANT@'s @LEST@ the
--     failure time is the violating act's stamp, which precedes the
--     deadline, so @AFTER 3 WITHIN 2 OF THE DEADLINE@ there is
--     @[violation+3, deadline+2]@ and may well be open: not compared. Under
--     @HENCE@ the join precedes the deadline for the same reason: not
--     compared;
--   * @OF e@ other than a bracketed noun: an instant with no relation to
--     the clock: never compared.
--
-- The slot and the modal are those of the obligation the deonton is
-- WRITTEN under, and they are its run-time ones only when the deonton is
-- the continuation itself ('EnclosingObligation.direct'). A deonton that
-- is an argument to a function, or a @WHERE@ local, is a value the machine
-- may attach under some other obligation's @HENCE@ or @LEST@ — the
-- lifecycle is bound at hand-off — so for it the @JOIN@ and @DEADLINE@
-- cases above are not compared at all; @THE ARMING@ still is, since it
-- precedes every origin wherever the value ends up.
--
-- The first cut compared a bare @AFTER@ against ANY anchor and refused
-- @AFTER 3 WITHIN 2 OF THE DEADLINE@ under @HENCE@, a window the machine
-- runs as @[join+3, deadline+2]@ — the adversarial pass of 2026-09-16
-- (findings F1 and R1-1) caught it with the offsets as parameters, where
-- the checker cannot look; its round 2 (R2-1) caught the same window
-- written under a @MUST@'s @LEST@ and handed as a value into a @SHANT@'s,
-- which runs it as @[violation+3, deadline+2]@. What the checker does not
-- compare, the run-time note still reports if it turns out empty.
checkWindowNotEmpty :: Maybe (Opening Name) -> Maybe (Deadline Name) -> Check ()
checkWindowNotEmpty mopen mdue = case (mopen, mdue) of
  (Just (MkOpening _ (Lit _ (NumericLit _ d1)) moa), Just edge@(MkDeadline _ (Lit _ (NumericLit _ d2)) (Just ca)))
    | d1 > d2 -> do
        menc <- asks (.enclosingObligation)
        when (sharesOrigin menc moa ca) $ addError (EmptyWindow edge d1 d2)
  _ -> pure ()
  where
    sharesOrigin menc moa ca = case moa of
      Just oa -> isJust (lifecyclePointOfAnchor oa) && lifecyclePointOfAnchor oa == lifecyclePointOfAnchor ca
      Nothing -> case lifecyclePointOfAnchor ca of
        Just LifecycleArming   -> True
        Just LifecycleJoin     -> direct && (slotIs InHence || (slotIs InLest && enclosingIs DMustNot))
        Just LifecycleDeadline -> direct && slotIs InLest && not (enclosingIs DMustNot)
        Just LifecycleInstant  -> False
        Nothing                -> False
      where
        direct = maybe False (.direct) menc
        slotIs s = maybe False (\ enc -> enc.slot == s) menc
        enclosingIs m = maybe False (\ enc -> enc.modal == m) menc

-- | The anchor after @OF@.
--
-- The three lifecycle anchors name positions in the life of the ENCLOSING
-- obligation, which 'enclosingObligation' describes; each is refused where
-- the position it names does not exist ('AnchorRefusal'):
--
--   * on a join line, @THE JOIN@ and @THE DEADLINE@ are refused outright —
--     that @WITHIN@ IS the group's deadline, and its join has not fired when
--     it is read; @THE ARMING@ there is the EVERY's own arming;
--   * on an act with no enclosing obligation, @THE JOIN@ and @THE DEADLINE@
--     are refused; @THE ARMING@ is the obligation's own arming, i.e. the
--     default, allowed and pointless;
--   * @THE JOIN@ under @LEST@ is refused (the join did not fire) — the
--     conservative reading of the question §5.1.1 leaves open;
--   * @THE DEADLINE@ is refused when the enclosing obligation has no
--     closing edge — no @WITHIN@ or @BEFORE@ on its act, no @WITHIN@ on its
--     join line.
--
-- The expression form is a NUMBER — an instant on the trace's own clock —
-- or a DATE, which the machine lowers with @DATE_SERIAL@; anything else is
-- refused naming both. The choice is biased: an expression of a
-- not-yet-known type is taken as a NUMBER.
--
-- The same slot serves the opening edge (@AFTER d OF …@, §5.1.2, built
-- 2026-09-16): the 'EdgeWord' only chooses the diagnostic's keyword.
checkAnchor :: EdgeWord -> DeadlinePosition -> Anchor Name -> Check (Anchor Resolved)
checkAnchor edge pos a = case a of
  -- under a SHANT's LEST the join is the violating act (§2.6 card A3);
  -- under any other LEST nothing joined
  AnchorJoin aann     -> AnchorJoin aann     <$ lifecycle (\ enc -> case enc.slot of
                                                             InLest | enc.modal /= DMustNot -> Just JoinUnderLest
                                                             _ -> Nothing)
  AnchorDeadline aann -> AnchorDeadline aann <$ lifecycle (\ enc ->
                                                             if enc.hasDeadline then Nothing else Just EnclosingHasNoDeadline)
  AnchorArming aann   -> pure (AnchorArming aann)
  AnchorAt aann e     -> AnchorAt aann <$> checkAnchorAt e
  where
    -- refuse per position, then per what the enclosing obligation has
    lifecycle :: (EnclosingObligation -> Maybe AnchorRefusal) -> Check ()
    lifecycle refuseWithin = case pos of
      JoinLineDeadline -> addError (AnchorUnavailable edge a OnJoinLine)
      ActDeadline -> do
        menc <- asks (.enclosingObligation)
        case menc of
          Nothing  -> addError (AnchorUnavailable edge a NoEnclosingObligation)
          Just enc -> forM_ (refuseWithin enc) (addError . AnchorUnavailable edge a)

    checkAnchorAt :: Expr Name -> Check (Expr Resolved)
    checkAnchorAt e = softprune $ errorContext (WhileCheckingExpression e) do
      (re, rt) <- inferExpr e
      t <- accept number rt `orElse` accept date rt `orElse` (number <$ addError (AnchorNotAnInstant edge e rt))
      setAnnResolvedType t Nothing re

    accept :: Type' Resolved -> Type' Resolved -> Check (Type' Resolved)
    accept t rt = do
      ok <- unify t rt
      if ok then pure t else empty

-- | A lifecycle position read as a VALUE (@THE JOIN@, @THE DEADLINE@,
-- @THE ARMING@ as an expression; EVERY-EACH-QUANTIFIER-SPEC §2.6 card B1,
-- RULED 2026-09-21, built 2026-10-24). The refusals are the anchor's
-- ('checkAnchor'), applied where the value is WRITTEN — B1 ratifies 1, 3
-- and 4 for exactly this form — with the wording of a value:
--
--   1. @THE JOIN@ \/ @THE DEADLINE@ with no enclosing obligation (the top
--      level, a @WHERE@ of a top-level rule, a top-level function's body);
--   2. @THE JOIN@ under a @LEST@ other than a @SHANT@'s (§2.6 card A3);
--   3. @THE JOIN@ \/ @THE DEADLINE@ anywhere in a join line's @WITHIN@;
--   4. @THE DEADLINE@ where the enclosing obligation has no closing edge.
--
-- @THE ARMING@ is refused by where the machine binds it (refusal 8, card
-- B1c, RULED 2026-10-24; 'ArmingUnavailable'). The machine binds it in a
-- deonton's own slots when it arms the obligation, only where no hand-off
-- bound one (B1's "bound only where absent"; 'L4.EvaluateLazy.Machine.withOwnArming'),
-- on a join line ('L4.EvaluateLazy.Machine.joinLineEnv'), and at every
-- @HENCE@ or @LEST@ hand-off. So it is admitted inside a deonton's own slots
-- ('inOwnSlots' — so at the top level, a deonton's @WITHIN@ reads its own
-- arming) or under a @HENCE@ or @LEST@ ('enclosingObligation'), and refused
-- everywhere else: a top-level @WHERE t MEANS THE ARMING@, a top-level
-- function's body, an @EVERY@'s @IN@ roll or @WHO@\/@WHOSE@ filter not
-- under any @HENCE@ or @LEST@. Those used to check clean and be refused by
-- the RUN on every input ('L4.EvaluateLazy.Machine.lifecycleValueRefusal',
-- which stays as the backstop). The bare anchor @OF THE ARMING@ needs no
-- such rule: an anchor is only ever written in a deonton's own slots.
--
-- What a noun reads (§2.6 B1, and the dossier's "obligation values rebind
-- dynamically at hand-off, NUMBER aliases capture lexically"): the binding
-- in the environment it is evaluated in. Written inline, that is the
-- nearest enclosing obligation's position where the noun is written —
-- inside the NEXT obligation's own @PROVIDED@ or @WITHIN@ still the
-- obligation this one continues, so @THE JOIN@ in the @PROVIDED@ of an
-- obligation under a @HENCE@ is the PREVIOUS act's time. Inside an
-- obligation handed on as a value (a @WHERE@ local, a @GIVEN@), the
-- machine rebinds the obligation's environment at hand-off
-- ('L4.EvaluateLazy.Machine.rebindLifecycle'), so the noun reads the
-- obligation it is attached to, as its anchors do; a NUMBER bound by
-- @WHERE@ is a thunk closed where it is written and keeps that instant.
-- The checker refuses by where the noun is WRITTEN either way.
checkLifecycle :: LifecyclePoint -> Expr Name -> Check ()
checkLifecycle p e = do
  guarded <- asks (.inGuard)
  -- THE INSTANT, the spelling until 2026-12-26: still read, and said so
  -- where it is written ('RenamedLifecycleNoun'). Not where it is refused
  -- below: that error is the one to read, and a file with it does not check.
  when (p == LifecycleInstant && guarded) $
    for_ (writtenAsTheInstant e) \ r ->
      addWarning $ RenamedLifecycleNoun (Just r) "THE INSTANT" (lifecyclePointWords p)
  -- A value of the program's own spelled like the noun is no longer what
  -- @THE <noun>@ reaches (LifecycleNounHidesName): say so where it is written.
  -- Which of those this module defines decides the remedy the warning
  -- offers: an imported one may live in a file the importer does not own.
  -- Only a value counts: a type of that spelling is not what a bare noun in
  -- an expression reaches, and the warning's remedy (drop THE) would fail.
  -- Not for THE TIME OF THE ACTION: five words are no article and a name, so
  -- no value can hide them, and the remedy (write the name without THE) would
  -- not parse as the value. The old spelling THE INSTANT does not warn either.
  spelled <- if p == LifecycleInstant
    then pure []
    else lookupRawNameInEnvironment (NormalName (lifecyclePointNoun p))
  let hidden = [ c | c@(_, _, KnownTerm{}) <- spelled ]
  curUri <- asks (.moduleUri)
  unless (null hidden) $
    addWarning $ LifecycleNounHidesName p (rangeOf e)
      [ n | (u, n, _) <- hidden, u.moduleUri == curUri ]
      [ n | (u, n, _) <- hidden, u.moduleUri /= curUri ]
  onLine <- asks (.onJoinLine)
  menc <- asks (.enclosingObligation)
  owned <- asks (.inOwnSlots)
  let refuse = addError . LifecycleUnavailable p e
  case p of
    LifecycleArming
      | owned || isJust menc -> pure ()
      | otherwise -> addError (ArmingUnavailable e)
    -- the stamp of the event a PROVIDED guard is matched against (N4, P2)
    LifecycleInstant
      | guarded -> pure ()
      | otherwise -> refuse InstantOutsideGuard
    _ | onLine -> refuse OnJoinLine
    LifecycleJoin -> case menc of
      Nothing -> refuse NoEnclosingObligation
      Just enc
        | enc.slot == InLest && enc.modal /= DMustNot -> refuse JoinUnderLest
        | otherwise -> pure ()
    LifecycleDeadline -> case menc of
      Nothing -> refuse NoEnclosingObligation
      Just enc
        | enc.hasDeadline -> pure ()
        | otherwise -> refuse EnclosingHasNoDeadline

-- | Where this lifecycle value was written @THE INSTANT@, the old spelling of
-- @THE TIME OF THE ACTION@, from the @THE@ to the end of @INSTANT@; 'Nothing'
-- when it was written any other way. Read off the node's own concrete syntax,
-- where the parser put the noun's tokens: both spellings are the one
-- 'LifecycleInstant'. (The node's own range runs on over the token after it,
-- which a strike-through in the editor would cross out.)
writtenAsTheInstant :: Expr Name -> Maybe SrcRange
writtenAsTheInstant e =
  case break isInstant toks of
    (before, inst : _) ->
      let from = case reverse (filter isThe before) of
            the : _ -> the
            [] -> inst
      in Just (MkSrcRange from.range.start inst.range.end (from.range.length + inst.range.length) from.range.moduleUri)
    _ -> Nothing
  where
    toks = [ t | AnnoCsn _ cluster <- (getAnno e).payload, t <- allClusterTokens cluster ]
    isInstant t = t.payload == Lexer.TIdentifiers (Lexer.TIdentifier "INSTANT")
    isThe t = t.payload == Lexer.TKeywords Lexer.TKThe

-- | The part of a deonton after its subject: the action (with its PROVIDED
-- guard), the deadline, and the two continuations. Shared by both subjects.
--
-- The continuations are checked with 'enclosingObligation' set to THIS
-- deonton, so that a nested obligation's anchored @WITHIN@ can be checked
-- against what this one has ('checkAnchor'). The nearest enclosing
-- obligation wins, which is also what the machine binds at run time.
--
-- The window's two edges are checked here too, the opening before the
-- closing as in the source; neither sees the pattern's binders (a @WITHIN@
-- never did, and an @AFTER@ is read at the same moment). 'hasDeadline' is
-- about the CLOSING edge only (@WITHIN@ or @BEFORE@): @THE DEADLINE@ under
-- an obligation that has an @AFTER@ and no closing edge is refused, as the
-- machine has no deadline to bind there.
checkDeontonBody
  :: Maybe (Expr Resolved) -> Type' Resolved -> Type' Resolved -> Maybe (Type' Resolved)
  -> RAction Name -> Maybe (Opening Name) -> Maybe (Deadline Name) -> Bool -> Bool -> Maybe (Expr Name) -> Maybe (Expr Name)
  -> Check (RAction Resolved, Maybe (Opening Resolved), Maybe (Deadline Resolved), Maybe (Expr Resolved), Maybe (Expr Resolved))
checkDeontonBody mPartyR partyT actionT given action opens due joinHasDeadline barrier hence lest = do
  -- Once these three have run, nothing reads the action again but the names it
  -- binds, and their types. So where a name in it has two meanings that both check, the rest of the
  -- rule runs once and not once for each: a chain of n obligations, each with such
  -- a name in its act, doubled n times (legalese/l4-ide#1346).
  ((actionR, boundByPattern), _) <- alikeAsOne snd do
    checked@(actionR, bound) <- ownSlots $ checkAction action actionT given
    checkPartyActionAgreement partyT actionT
    forM_ mPartyR \partyR ->
      checkRegulativeActorAgreement partyT partyR (actionReadOfPattern actionR.action)
    (checked,) <$> boundKey bound
  let rTy = contract partyT actionT
      hasDeadline = isJust due || joinHasDeadline
      inSlot slot = local \ env -> env { enclosingObligation = Just (MkEnclosingObligation slot hasDeadline action.modal True), onJoinLine = False }
  opensR <- ownSlots $ traverse checkOpening opens
  dueR <- ownSlots $ traverse (checkDeadline ActDeadline) due
  checkWindowNotEmpty opens due
  -- What the action's pattern bound is read in the @HENCE@ where the act was
  -- done and one party did it. A @SHANT@'s @HENCE@ runs when nobody did the
  -- act, and a barrier's runs once for all its members, each of which bound a
  -- name of its own: neither has a value for what the pattern bound, so
  -- there it is not in scope (the machine's @HENCE@ of those two has never
  -- had it, and a name that stood for it stopped a run with an internal
  -- error, legalese\/l4-ide#1362 and #1306). A name of the same spelling in an
  -- action there is a new one, as it is anywhere nothing of that spelling is
  -- in scope; read as a value it is not found, and is reported as what it is.
  let followupBinders = case () of
        _ | action.modal == DMustNot -> Just HeldBackKept
          | barrier                  -> Just HeldBackGroup
          | otherwise                -> Nothing
      readInHence k = case followupBinders of
        Nothing  -> extendKnownBound boundByPattern k
        Just why -> local (\ env -> env { heldBackBinders = [ (r, why) | ci <- boundByPattern, r <- ci.names ] <> env.heldBackBinders }) k
  -- a remedy is kept without a date when a last day is over, and what it leads back
  -- to is due then again
  henceR <- traverse (\e -> readInHence $ inSlot InHence $ local (\ env -> env { toALastDay = True <$ env.toALastDay }) $ checkExpr ExpectRegulativeFollowupContext e rTy) hence
  lestR <- traverse (\e -> inSlot InLest $ local (\ env -> env { toALastDay = False <$ env.toALastDay }) $ checkExpr ExpectRegulativeFollowupContext e rTy) lest
  pure (actionR, opensR, dueR, henceR, lestR)

-- | What a rule can tell the names that its act binds apart by: each name and its
-- type. Two readings of the act can bind one name at two types. 'Nothing', and no
-- telling, where a type is not known yet.
boundKey :: [CheckInfo] -> Check (Maybe [([Unique], TypeKey)])
boundKey = fmap sequence . traverse \ ci -> case ci.checkEntity of
  KnownTerm t _ -> do
    k <- typeKey <$> applySubst t
    pure (if hasInfVarKey k then Nothing else Just (map getUnique ci.names, k))
  _ -> pure Nothing

-- | The cast of an @EVERY Cast v@: a data constructor whose result type is the
-- party type. A constructor with a payload (@Tenant HAS name IS A STRING@) has
-- a function type; only its result must agree, since the quantifier ranges
-- over the values it builds, not over its fields.
checkQuantifierCast :: Type' Resolved -> Name -> Check (Resolved, [Name])
checkQuantifierCast partyT c = do
  (rc, ct) <- resolveConstructor c
  t <- instantiate ct
  expect ExpectQuantifierCastContext partyT (resultType t)
  rc' <- setAnnResolvedTypeOfResolved t (Just Constructor) rc
  pure (rc', castFields ct)
  where
    resultType = \ case
      Forall _ _ t' -> resultType t'
      Fun _ _ t'    -> resultType t'
      t'            -> t'
    -- The fields of the cast, in declaration order: a record constructor's
    -- type is a function from its NAMED arguments, and those names are the
    -- field names @WHOSE@ reads (§13.6).
    castFields = \ case
      Forall _ _ t' -> castFields t'
      Fun _ onts _  -> [ getName n | MkOptionallyNamedType _ (Just n) _ <- onts ]
      _             -> []

-- | The quantifier's filter, @WHO@ or @WHOSE@ ('L4.Syntax.Filter'; §13.6,
-- RULED 2026-09-21).
--
-- @WHO@ is checked as written. @WHOSE@ is the same expression with one thing
-- filled in: the FIRST word of each operand is a field of the cast, and this
-- rewrites it to @v's field@ before checking. The rule is POSITIONAL — only
-- the first word of an operand is touched, so no other bare name changes
-- meaning and nothing turns on what else is in scope. That is what lets
-- @WHOSE@ exist without field-opening reaching regulatives (which would make
-- every bare name in the rule a candidate: §11.7 of IMPLICIT-PROPS-DESIGN,
-- and the interaction PATTERN-REFERENCE-RULE-SPEC §10 item 4 flags).
--
-- Operands are the top-level @AND@\/@OR@ chain, so the asyndetic operators
-- (@...@, @..@) give one constraint per line for free.
checkQuantifierFilter :: Maybe (Name, [Name]) -> Name -> Filter Name -> Check (Filter Resolved)
checkQuantifierFilter mCastFields v = \ case
  Who ann e   -> Who ann <$> checkExpr ExpectQuantifierFilterContext e boolean
  Whose ann e -> do
    (e', ok) <- rewriteWhose mCastFields v e
    -- A word WHOSE could not read as a field has no meaning to fall back on:
    -- checking it anyway makes the checker report the unknown name and then
    -- the operator it could not disambiguate around it, and those two
    -- generic errors arrive BEFORE the one that says what is wrong. So the
    -- filter is checked as written only when every operand was read; when one
    -- was not, this rule's filter is the constant TRUE for the rest of the
    -- pass (the module is in error either way, and nothing runs).
    Whose ann <$> checkExpr ExpectQuantifierFilterContext (if ok then e' else whoseTrue ann) boolean

-- | Rewrite the first word of each operand of a @WHOSE@ filter into a
-- projection on the member. Reports, and leaves the operand alone, when that
-- word is not a field of the cast — or when the operand does not begin with a
-- word at all.
rewriteWhose :: Maybe (Name, [Name]) -> Name -> Expr Name -> Check (Expr Name, Bool)
rewriteWhose mCastFields v = operands
  where
    -- the top-level AND/OR chain: each branch is its own constraint, which is
    -- what makes the asyndetic operators (@...@, @..@) one line per field
    operands = \ case
      And ann e1 e2 -> do
        (e1', ok1) <- operands e1
        (e2', ok2) <- operands e2
        pure (And ann e1' e2', ok1 && ok2)
      Or ann e1 e2 -> do
        (e1', ok1) <- operands e1
        (e2', ok2) <- operands e2
        pure (Or ann e1' e2', ok1 && ok2)
      e -> operand e

    operand e = case mCastFields of
      Nothing -> do
        addError (WhoseWithoutCast v e)
        pure (e, False)
      Just (cast, fields) -> leftmost cast fields e

    -- The FIRST word of the operand, by source position: descend the left
    -- spine, and into an application's first argument only when that argument
    -- was written before the head (an infix operator like @AT LEAST@). A
    -- projection is already explicit and is left alone, which is what makes
    -- the printed form (@WHOSE t's arrears …@) read back the same.
    leftmost cast fields e = case e of
      App ann n []                          -> project ann cast fields n
      App ann n (a : as) | startsBefore a n -> rebuild (\ a' -> App ann n (a' : as)) a
      Equals ann a b                        -> rebuild (\ a' -> Equals ann a' b) a
      Leq ann a b                           -> rebuild (\ a' -> Leq ann a' b) a
      Geq ann a b                           -> rebuild (\ a' -> Geq ann a' b) a
      Lt ann a b                            -> rebuild (\ a' -> Lt ann a' b) a
      Gt ann a b                            -> rebuild (\ a' -> Gt ann a' b) a
      Plus ann a b                          -> rebuild (\ a' -> Plus ann a' b) a
      Minus ann a b                         -> rebuild (\ a' -> Minus ann a' b) a
      Times ann a b                         -> rebuild (\ a' -> Times ann a' b) a
      DividedBy ann a b                     -> rebuild (\ a' -> DividedBy ann a' b) a
      Modulo ann a b                        -> rebuild (\ a' -> Modulo ann a' b) a
      Cons ann a b                          -> rebuild (\ a' -> Cons ann a' b) a
      Implies ann a b                       -> rebuild (\ a' -> Implies ann a' b) a
      Proj {}                               -> pure (e, True)
      _                                     -> do
        addError (WhoseOperandNotBare e)
        pure (e, False)
      where
        rebuild k a = do
          (a', ok) <- leftmost cast fields a
          pure (k a', ok)

    project ann cast fields n
      | rawName n `elem` map rawName fields = pure (whoseProjection ann v n, True)
      | otherwise                           = do
          addError (WhoseNotAField n cast fields)
          pure (App ann n [], False)

    startsBefore a n = case (rangeOf a, rangeOf n) of
      (Just ra, Just rn) -> ra.start < rn.start
      _                  -> False

-- | The filter a @WHOSE@ falls back to when one of its operands could not be
-- read: the constant @TRUE@, so that the words the checker could not make
-- sense of raise ONE diagnostic — the one that explains them — instead of an
-- unknown name and an ambiguous operator around it. Only ever reached in a
-- module that is already in error.
whoseTrue :: Anno -> Expr Name
whoseTrue ann = App a (MkName a (NormalName "TRUE")) []
  where
    a = Anno mempty (rangeOf ann) [mkHoleWithSrcRangeHint (rangeOf ann)]

-- | @v's f@ for a @WHOSE@ read, built exactly as field opening builds its own
-- (@L4.Desugar.projectOn@): the read's range on the projection AND on its
-- operand, two range-hinted token-free holes so the semantic-token pass
-- reaches the label, and a range-less member occurrence so the read is not
-- recorded as a reference at the EVERY line.
whoseProjection :: Anno -> Name -> Name -> Expr Name
whoseProjection ann v n =
  Proj (Anno mempty (rangeOf ann) [ hole, mkHoleWithSrcRangeHint (rangeOf n) ])
    (Var (Anno mempty (rangeOf ann) [hole]) (clearSourceAnno v))
    n
 where
  hole = mkHoleWithSrcRangeHint (rangeOf ann)

checkAction :: RAction Name -> Type' Resolved -> Maybe (Type' Resolved) -> Check (RAction Resolved, [CheckInfo])
checkAction MkAction {anno, modal, action, provided = mprovided} actionT given = do
  (pat, bounds) <- checkActionPattern action actionT given
  -- NOTE: the provided clauses must evaluate to booleans
  provided <- forM mprovided \provided -> do
    providedR <- extendKnownBound bounds $ local (\ env -> env {inGuard = True}) do
      checkExpr ExpectRegulativeProvidedContext provided boolean
    -- N4 (P2): NOW here is the wall clock; the time of the action is THE TIME OF THE ACTION.
    -- Only this guard is walked, never the module.
    for_ (wallClockReads providedR) \ (word, e) -> addWarning (NowInGuard word (rangeOf e))
    pure providedR
  pure (MkAction {anno, modal, action = pat, provided}, bounds)

-- | The reads of the wall clock (@NOW@, @TODAY@, @CURRENTTIME@) in an
-- expression, applied or bare, with the word each was written as.
wallClockReads :: Expr Resolved -> [(Text, Expr Resolved)]
wallClockReads e =
  [ (w, x)
  | x <- Optics.toListOf (Optics.cosmosOf (gplate @(Expr Resolved))) e
  , Just w <- [wordOf x]
  ]
  where
    wordOf = \ case
      Var _ r   -> clock r
      App _ r _ -> clock r
      _         -> Nothing
    clock r
      | u == nowSerialUnique     = Just "NOW"
      | u == todaySerialUnique   = Just "TODAY"
      | u == currentTimeUnique   = Just "CURRENTTIME"
      | otherwise                = Nothing
      where u = getUnique r

-- | Rung 2 of actor-indexed actions: a PARTY may only be obligated to perform
-- its /own/ actions. When the action's type is a single-index, actor-typed
-- action (e.g. @Action Drinker@), require that actor index to agree with the
-- party's type — so @PARTY AnEater MUST Drink@ under @DEONTIC Eater (Action
-- Drinker)@ is rejected, while @DEONTIC Eater (Action Eater)@ is accepted.
--
-- The index is already an ordinary HM type argument (a @MEANS@-defined
-- @Drink@ has type @Action Drinker@), so this is one nominal-equality
-- constraint — no GADTs, no dependent types. See
-- specs/todo/DEONTIC-PARTY-ACTION-AGREEMENT-SPEC.md.
--
-- Scope (deliberately narrow, so existing contracts are untouched):
--
--   * arity-0 action types (plain enums / unions — the whole current corpus,
--     and multi-agent @DEONTIC Party Action@ contracts) carry no actor index,
--     so the check is a no-op and residuation is preserved;
--   * arity-2+ action types (e.g. @Action Object Actor@) have no unambiguous
--     "the actor" index, so we conservatively skip rather than guess which
--     argument is the actor;
--   * only single-index (@Action who@) actions are constrained.
checkPartyActionAgreement :: Type' Resolved -> Type' Resolved -> Check ()
checkPartyActionAgreement partyT actionT = do
  partyT'  <- applySubst partyT
  actionT' <- applySubst actionT
  case actionT' of
    -- exactly one type argument: that argument is the action's actor index
    TyApp _ _ [idx] -> expect ExpectPartyActionAgreementContext partyT' idx
    _               -> pure ()

-- | Rung 3, value-actor encoding: when actors are ordinary /values/ (e.g.
-- @DECLARE Actor IS ONE OF Eater, Drinker@), a @PARTY p MUST a@ obligation (and
-- a @PARTY p DOES a@ event) must have the party @p@ equal to the action @a@'s
-- /performer/ — so @PARTY Drinker MUST eat@ is rejected.
--
-- This is a /value/ comparison (both actors are constructors of the same party
-- type), not a type equality, so it complements — rather than duplicates —
-- 'checkPartyActionAgreement' (which fires only for type-indexed actions).
--
-- The principle (decided by Claude 2026-12-14, pending Meng): the check refuses
-- only what it can decide at check time. It refuses when the party and the
-- performer are both known members of the party type, that is, two different
-- data constructors. It says nothing when either is a value it cannot see: an
-- input, a local, a constant that is not defined as a bare constructor, a call.
-- Two different inputs may be equal at run time, and a constructor against an
-- input may be the same one, so neither is refused.
--
-- What it can see, besides a constructor written out:
--
--   * a constant defined as a bare constructor (@who MEANS Alice@), through its
--     definition ('actorOfName');
--   * a pinned action (@eat MEANS Action OF Eater, "eat"@) and a call to a rule
--     (@send Alice Bob@), which it reads /through/: the rule's body, a plain
--     constructor application over the rule's inputs, with the call's arguments
--     put in for the inputs ('performerOfExpr'). A rule whose body is anything
--     else is not read, and neither is a rule declared in another file.
--   * an action written out as a constructor with its fields, in an obligation
--     ('ActionAsConstructor') or as a named construction ('AppNamed').
--
-- Which field is the performer is decided by the constructor's declared field
-- types, not by the values written in them: it is the first field whose type is
-- the party type, and if the text does not settle that field, nothing is said
-- ('firstActorField'). A field after it is never read in its place.
checkRegulativeActorAgreement :: Type' Resolved -> Expr Resolved -> Maybe ActionRead -> Check ()
checkRegulativeActorAgreement partyT partyR mAction = do
  partyT' <- expandedType [] partyT
  case (partyT', mAction) of
    (TyApp {}, Just action) -> let ph = PartyTy partyT' in
      actorOfValue ph 0 noInputs partyR >>= \ case
        FieldIsParty party -> do
          mPerformer <- performerOfAction ph action
          forM_ mPerformer \ performer ->
            unless (getUnique party == getUnique performer) $
              -- The party as it is written, so that the error points at it and
              -- not at the definition of a constant it was read through.
              addError (RegulativeActorMismatch (fromMaybe party (partySite partyR)) performer (actionName action))
        _ -> pure ()
    _ -> pure ()
 where
  actionName = \ case
    ActionAsExpr n _        -> n
    ActionAsConstructor n _ -> n
  partySite = \ case
    App _ n [] -> Just n
    Var _ n    -> Just n
    _          -> Nothing

-- | The party type of the contract, applied to its arguments, with its synonyms
-- expanded: @Party NUMBER@, and not the type constructor @Party@ alone. A
-- member of @Party STRING@ is not a member of it.
newtype PartyTy = PartyTy (Type' Resolved)

-- | What the performer check reads of an action: the name that the diagnostic
-- reports, and the shape its performer is looked for in.
data ActionRead
  = ActionAsExpr Resolved (Expr Resolved)
    -- ^ An action that is an expression: a bare pinned name, a call, a named
    -- construction, the action of an event. Read by 'performerOfExpr'.
  | ActionAsConstructor Resolved [Pattern Resolved]
    -- ^ A data constructor applied to its fields in an obligation's action
    -- pattern. Read on the pattern: a field it binds (@d@) has no expression
    -- spelling.

-- | What the performer check reads of an action that is an expression: an
-- event's action, or a parenthesised one in an obligation.
actionReadOfExpr :: Expr Resolved -> Maybe ActionRead
actionReadOfExpr = \ case
  e@(App _ n _)       -> Just (ActionAsExpr n e)
  e@(AppNamed _ n _ _) -> Just (ActionAsExpr n e)
  _                   -> Nothing

-- | Recover what the performer check can read from a regulative action
-- pattern: a bare pinned action name (already turned into a value reference by
-- the pattern checker), the @EXACTLY f a b@ form used for an applied action, or
-- a data constructor applied to its fields (@\`give a direction\` x d@).
actionReadOfPattern :: Pattern Resolved -> Maybe ActionRead
actionReadOfPattern = \ case
  PatExpr _ e                 -> actionReadOfExpr e
  PatApp ann n []             -> Just (ActionAsExpr n (App ann n []))
  PatApp _   n fields@(_ : _) -> Just (ActionAsConstructor n fields)
  _                           -> Nothing

-- | A rule's input, bound to the argument a call gave it, together with the
-- scope that argument was written in.
newtype ActorEnv = ActorEnv (Map Unique (Expr Resolved, ActorEnv))

-- | No inputs bound: the scope of a constant, or of the action itself.
noInputs :: ActorEnv
noInputs = ActorEnv Map.empty

bindInputs :: [(Unique, (Expr Resolved, ActorEnv))] -> ActorEnv
bindInputs = ActorEnv . Map.fromList

lookupInput :: Resolved -> ActorEnv -> Maybe (Expr Resolved, ActorEnv)
lookupInput n (ActorEnv m) = Map.lookup (getUnique n) m

-- | How many steps the performer check follows before it gives up: the rules
-- called, the constants named and the arguments passed through, each counted
-- once. A chain this long is not one anyone wrote, and a cycle is cut by it. A
-- rule that calls a rule costs two steps, one for the call and one for each
-- argument's hop back to its caller, so the limit is generous: a chain of 100
-- rules is followed, and so is one of 250 constants.
actorDepthLimit :: Int
actorDepthLimit = 256

-- | What one value is, to the performer check.
data ActorField
  = FieldIsParty Resolved
    -- ^ A data constructor of the party type, written bare or reached through a
    -- constant defined as one: a known value.
  | FieldNotParty
    -- ^ A value that cannot be the party: a literal, or a constructor of some
    -- other type.
  | FieldUnreadable
    -- ^ Anything the text does not settle: a fresh name the pattern binds, an
    -- input, a local, a constant that is not a bare constructor, a call, a
    -- constructor with fields of its own, a @FOLLOWED BY@, a field a named
    -- construction has no entry for.

-- | The performer of an action, if the text settles it.
performerOfAction :: PartyTy -> ActionRead -> Check (Maybe Resolved)
performerOfAction ph = \ case
  ActionAsExpr _ e -> performerOfExpr ph 0 noInputs e
  ActionAsConstructor c fields ->
    declaredFields c >>= \ case
      Just (quantified, slots) | length slots == length fields ->
        firstActorField ph quantified
          [ (ty, patternField p) | ((_, ty), p) <- zip slots fields ]
      _ -> pure Nothing
 where
  patternField = \ case
    PatApp _ n []  -> actorOfName ph 0 noInputs n
    PatExpr _ e    -> actorOfValue ph 0 noInputs e   -- @EXACTLY Ctor@, a reference
    PatLit {}      -> pure FieldNotParty
    _              -> pure FieldUnreadable

-- | The /performer/ of an action expression, by the SVO subject-first canon:
-- the first actor-typed field of the value it builds. One rule covers every way
-- an action carries its actors —
--
--   * a /pinned/ constant — @eat MEANS Action OF Eater, …@ or
--     @aliceToBob MEANS SendMessage OF Alice, Bob, …@ — whose actors live in
--     the record body (resolve the name, recurse into the body);
--   * a constructor applied at the use site, positionally or by name;
--   * a call to a rule — @send Alice Bob@ — read through its body, with the
--     arguments put in for the rule's inputs, so that the performer is the one
--     the rule builds into the act and not the first argument it takes;
--   * a record update, whose written fields replace the base's.
--
-- 'Nothing' whenever the text does not settle it.
performerOfExpr :: PartyTy -> Int -> ActorEnv -> Expr Resolved -> Check (Maybe Resolved)
performerOfExpr ph depth env e
  | depth > actorDepthLimit = pure Nothing
  | otherwise = case e of
      App _ f []           -> throughName f
      App _ f args@(_ : _) -> call f [ (a, env) | a <- args ]
      AppNamed _ f nes mo  -> namedCall f nes mo
      Update {}            -> update
      _                    -> pure Nothing
 where
  -- A name: one of the inputs of the rule being read through, or a constant.
  throughName f = case lookupInput f env of
    Just (e', env') -> performerOfExpr ph (depth + 1) env' e'
    Nothing ->
      use #constBodies >>= \ bodies ->
        case Map.lookup (getUnique f) bodies of
          Just ([], body) -> performerOfExpr ph (depth + 1) noInputs body
          _               -> pure Nothing

  -- A positional call: a constructor's fields, or a rule's inputs.
  call f args =
    termEntry f >>= \ case
      Just (_, Constructor) ->
        declaredFields f >>= \ case
          Just (quantified, slots) | length slots == length args ->
            firstActorField ph quantified
              [ (ty, actorOfValue ph (depth + 1) aenv a) | ((_, ty), (a, aenv)) <- zip slots args ]
          _ -> pure Nothing
      _ ->
        ruleBody f >>= \ case
          Just (params, body) | length params == length args ->
            performerOfExpr ph (depth + 1)
              (bindInputs (zip (map getUnique params) args)) body
          _ -> pure Nothing

  -- A named call: a constructor's fields by name, or a rule's inputs by the
  -- order the checker recorded.
  namedCall f nes mo =
    termEntry f >>= \ case
      Just (_, Constructor) ->
        declaredFields f >>= \ case
          Just (quantified, slots)
            | Just named <- traverse (\ (mu, ty) -> fmap (\ u -> (u, ty)) mu) slots ->
                let written = writtenFields nes
                in firstActorField ph quantified
                     [ (ty, maybe (pure FieldUnreadable) (actorOfValue ph (depth + 1) env) (lookup u written))
                     | (u, ty) <- named ]
          _ -> pure Nothing
      _ ->
        ruleBody f >>= \ case
          Just (params, body)
            | Just order <- mo, length order == length nes ->
                performerOfExpr ph (depth + 1)
                  (bindInputs
                    [ (getUnique p, (a, env))
                    | (MkNamedExpr _ _ a, i) <- zip nes order
                    , i >= 0
                    , Just p <- [listToMaybe (drop i params)] ])
                  body
          _ -> pure Nothing

  update =
    recordRead (depth + 1) env e >>= \ case
      Just (quantified, fields) ->
        firstActorField ph quantified
          [ (ty, maybe (pure FieldUnreadable) (\ (v, venv) -> actorOfValue ph (depth + 1) venv v) mv)
          | (_, ty, mv) <- fields ]
      Nothing -> case e of
        Update _ _ nes _ -> subjectOverUnreadBase ph depth env (writtenFields nes)
        _                -> pure Nothing

-- | The body of a rule, with its inputs: only for a rule declared in this file
-- ('CheckState.constBodies' is not carried across imports).
ruleBody :: Resolved -> Check (Maybe ([Resolved], Expr Resolved))
ruleBody f =
  use #constBodies >>= \ bodies ->
    pure case Map.lookup (getUnique f) bodies of
      Just (params@(_ : _), body) -> Just (params, body)
      _                           -> Nothing

-- | What a value is: a bare data constructor of the party type, a constant
-- defined as one, a name one of the rule's inputs stands for, or nothing the
-- text settles.
actorOfValue :: PartyTy -> Int -> ActorEnv -> Expr Resolved -> Check ActorField
actorOfValue ph depth env = \ case
  App _ n [] -> actorOfName ph depth env n
  Var _ n    -> actorOfName ph depth env n
  Lit {}     -> pure FieldNotParty
  _          -> pure FieldUnreadable

actorOfName :: PartyTy -> Int -> ActorEnv -> Resolved -> Check ActorField
actorOfName ph depth env n
  | depth > actorDepthLimit = pure FieldUnreadable
  | Just (e, env') <- lookupInput n env = actorOfValue ph (depth + 1) env' e
  | otherwise =
      termEntry n >>= \ case
        Just (ty, Constructor) -> do
          let (quantified, resultTy) = splitForall ty
          typeVsParty ph quantified resultTy >>= \ case
            IsParty    -> pure (FieldIsParty n)
            NotParty   -> pure FieldNotParty
            MaybeParty -> pure FieldUnreadable
        -- An input, a local or a constant. Only a constant defined as a bare
        -- constructor has a value the check can see.
        _ ->
          use #constBodies >>= \ bodies ->
            case Map.lookup (getUnique n) bodies of
              Just ([], body) -> actorOfValue ph (depth + 1) noInputs body
              _               -> pure FieldUnreadable
-- | The type variables a type quantifies, and what is left of it.
splitForall :: Type' Resolved -> ([Unique], Type' Resolved)
splitForall = go []
  where
    go qs = \ case
      Forall _ ns t -> go (qs ++ map getUnique ns) t
      t             -> (qs, t)

-- | The fields of a record value that can be read off the text, with their types
-- and each one's value where it is known, in declared order, and the type
-- variables the record's constructor quantifies. 'Nothing' when the value
-- cannot be read, as for an input or the result of a rule that is not a plain
-- constructor application.
recordRead :: Int -> ActorEnv -> Expr Resolved -> Check (Maybe ([Unique], [(Unique, Type' Resolved, Maybe (Expr Resolved, ActorEnv))]))
recordRead depth env e
  | depth > actorDepthLimit = pure Nothing
  | otherwise = case e of
      AppNamed _ c nes _ ->
        namedRecord c >>= \ case
          Just (q, fields) ->
            let written = writtenFields nes
            in pure (Just (q, [ (u, ty, (\ v -> (v, env)) <$> lookup u written) | (u, ty) <- fields ]))
          Nothing -> pure Nothing
      App _ c args@(_ : _) ->
        termEntry c >>= \ case
          Just (_, Constructor) ->
            namedRecord c >>= \ case
              Just (q, fields) | length fields == length args ->
                pure (Just (q, [ (u, ty, Just (a, env)) | ((u, ty), a) <- zip fields args ]))
              _ -> pure Nothing
          _ ->
            ruleBody c >>= \ case
              Just (params, body) | length params == length args ->
                recordRead (depth + 1) (bindInputs (zip (map getUnique params) [ (a, env) | a <- args ])) body
              _ -> pure Nothing
      App _ f [] -> case lookupInput f env of
        Just (e', env') -> recordRead (depth + 1) env' e'
        Nothing ->
          use #constBodies >>= \ bodies ->
            case Map.lookup (getUnique f) bodies of
              Just ([], body) -> recordRead (depth + 1) noInputs body
              _               -> pure Nothing
      Update _ base nes _ ->
        recordRead (depth + 1) env base >>= \ case
          Just (q, fields) ->
            let written = writtenFields nes
            in pure (Just (q, [ (u, ty, maybe mv (\ v -> Just (v, env)) (lookup u written)) | (u, ty, mv) <- fields ]))
          Nothing -> pure Nothing
      _ -> pure Nothing
 where
  -- A record constructor's fields, when every one of them has a name.
  namedRecord c =
    declaredFields c >>= \ case
      Just (q, slots) | Just named <- traverse (\ (mu, ty) -> fmap (\ u -> (u, ty)) mu) slots -> pure (Just (q, named))
      _ -> pure Nothing

-- | The performer of an update of a record that cannot be read: the written
-- fields are all there is to go on, so the record's fields are taken in the
-- order they were declared, and the answer is given up ('Nothing') at the first
-- field that is carried from the base and could hold a party.
subjectOverUnreadBase :: PartyTy -> Int -> ActorEnv -> [(Unique, Expr Resolved)] -> Check (Maybe Resolved)
subjectOverUnreadBase ph depth env written = do
  ei <- asks (.entityInfo)
  let declared =
        listToMaybe
          [ (q, named)
          | (_, (_, KnownTerm ty Constructor)) <- Map.toList ei
          , let (q, fields) = declaredFieldsOfType ty
          , Just named <- [traverse (\ (mu, t) -> fmap (\ u -> (u, t)) mu) fields]
          , any ((`elem` map fst named) . fst) written
          ]
  case declared of
    Nothing -> pure Nothing
    Just (q, named) ->
      firstActorField ph q
        [ (ty, maybe (pure FieldUnreadable) (actorOfValue ph (depth + 1) env) (lookup u written))
        | (u, ty) <- named ]

-- | A type with the synonym at its head expanded, and the arguments left as they
-- are. A field declared with a synonym of the party type is of the party type,
-- and a bare comparison of heads does not see it.
--
-- Given the type variables a constructor quantifies, it stops at one: a variable
-- has no entry in the environment to expand, so asking for one is an internal
-- error, and a synonym can expand to one (@DECLARE Id a IS a@, then a field of
-- type @Id a@), after which the walk lands on it.
expandedType :: [Unique] -> Type' Resolved -> Check (Type' Resolved)
expandedType variables t = applySubst t >>= go (0 :: Int)
 where
  go fuel ty = case ty of
    TyApp _ r _ | getUnique r `elem` variables -> pure ty
    TyApp _ r args
      | fuel < 32 -> tryExpandTypeSynonym r args >>= \ case
          Just t' -> go (fuel + 1) t'
          Nothing -> pure ty
    _ -> pure ty

-- | Whether a type is the party type, as far as the text settles it.
data PartyMatch
  = IsParty
    -- ^ The same type constructor once synonyms are expanded, and arguments that
    -- agree; a type variable the constructor quantifies agrees with anything.
  | NotParty
    -- ^ A different type constructor, or a different argument: a member of
    -- @Party STRING@ is not a member of @Party NUMBER@.
  | MaybeParty
    -- ^ An argument that is not settled yet, as the argument of the party type is
    -- when a contract is checked before its @GIVETH@ has fixed it. Nothing can
    -- be said, and the check says nothing.
  deriving stock (Eq)

-- | Whether a type is the party type of the contract, argument for argument.
typeVsParty :: PartyTy -> [Unique] -> Type' Resolved -> Check PartyMatch
typeVsParty (PartyTy partyT) quantified ty0 = agree (0 :: Int) ty0 partyT
 where
  agree fuel a b = do
    a' <- expandedType quantified a
    b' <- expandedType [] b
    case (a', b') of
      (TyApp _ r1 args1, _)
        | null args1 && getUnique r1 `elem` quantified -> pure IsParty
      (InfVar {}, _) -> pure MaybeParty
      (_, InfVar {}) -> pure MaybeParty
      (TyApp _ r1 args1, TyApp _ r2 args2)
        | getUnique r1 /= getUnique r2             -> pure NotParty
        | length args1 /= length args2 || fuel > 8 -> pure MaybeParty
        | otherwise -> combine <$> traverse (uncurry (agree (fuel + 1))) (zip args1 args2)
      _ -> pure IsParty
  combine ms
    | NotParty `elem` ms   = NotParty
    | MaybeParty `elem` ms = MaybeParty
    | otherwise            = IsParty

-- | The written fields of a list, by the 'Unique' of the field.
writtenFields :: [NamedExpr Resolved] -> [(Unique, Expr Resolved)]
writtenFields nes = [ (getUnique n, v) | MkNamedExpr _ n v <- nes ]

-- | The arguments of a named application, in the order of the callee's declared
-- parameters (the type checker's @order@ list), not in the order they were
-- written or filled in. A default the checker adds ('supplyAppNamed') comes
-- last in the list, so reading the list as it stands made the performer the
-- next party-typed field after the one left out: an action that left its
-- subject field out to a @TYPICALLY@ was performed by the recipient (review
-- silent N1, 2026-10-03). An entry for a section binder the site overrides (a
-- negative index, see 'implicitSupplyIndex') is not a field of the callee and
-- is left out. With no order recorded, the written order stands.
--
-- Used only for the key of a value ('headKey'), which has to tell apart what
-- the performer check can tell apart.
declaredOrderArgs :: [NamedExpr Resolved] -> Maybe [Int] -> [Expr Resolved]
declaredOrderArgs nes = \ case
  Just order | length order == length nes ->
    map snd (sortOn fst [ (i, a) | (i, MkNamedExpr _ _ a) <- zip order nes, i >= 0 ])
  _ -> [ a | MkNamedExpr _ _ a <- nes ]

-- | The head of an argument, for the key of a value: the name it is, if it is
-- a bare name.
argHead :: Expr Resolved -> Maybe Resolved
argHead = \ case
  App _ n [] -> Just n
  Var _ n    -> Just n
  _          -> Nothing

-- | The type of a name, and what kind of name it is, as the checker registered
-- it.
termEntry :: Resolved -> Check (Maybe (Type' Resolved, TermKind))
termEntry n = do
  ei <- asks (.entityInfo)
  pure case snd <$> Map.lookup (getUnique n) ei of
    Just (KnownTerm ty tk) -> Just (ty, tk)
    _                      -> Nothing

-- | The first field that is an actor, read as 'checkRegulativeActorAgreement'
-- says: a bare member of the party type is the performer; a field of the party's
-- type (or of a type that may be it) that is not one ends the search with no
-- answer; any other field is passed over. Takes the field types in declared
-- order, each with the reading of the value that fills it.
--
-- The difference from taking the first value that happens to be a constructor of
-- the party type is the one that matters: a field that holds a name the pattern
-- binds, an input or a call is not skipped, because skipping it takes a later
-- field, the recipient of @\`copy to\` x \`the Committee\`@, for the performer, and
-- refuses a party that may well be the performer.
firstActorField :: PartyTy -> [Unique] -> [(Type' Resolved, Check ActorField)] -> Check (Maybe Resolved)
firstActorField ph quantified = go
  where
    go [] = pure Nothing
    go ((slotTy, readField) : rest) =
      -- A field whose type is not settled (an unsolved variable, a quantified
      -- one) may be the party type, so it counts as an actor field, and so does
      -- a synonym of one. A field of another instance of a type with a
      -- parameter does not: a member of @Party STRING@ is not a performer of a
      -- contract over @Party NUMBER@. Where the text does not settle which it
      -- is, nothing is said.
      typeVsParty ph quantified slotTy >>= \ case
        NotParty   -> go rest
        MaybeParty -> pure Nothing
        IsParty ->
          readField >>= \ case
            FieldIsParty c  -> pure (Just c)
            FieldNotParty   -> go rest
            FieldUnreadable -> pure Nothing

-- | The quantified type variables of a data constructor, and its fields, in
-- declared order, each with its name when it has one; 'Nothing' for a name that
-- is not a constructor.
declaredFields :: Resolved -> Check (Maybe ([Unique], [(Maybe Unique, Type' Resolved)]))
declaredFields c =
  termEntry c >>= \ case
    Just (ty, Constructor) -> pure (Just (declaredFieldsOfType ty))
    _                      -> pure Nothing

-- | The quantified type variables and the fields of a constructor's type.
declaredFieldsOfType :: Type' Resolved -> ([Unique], [(Maybe Unique, Type' Resolved)])
declaredFieldsOfType = go []
  where
    go qs = \ case
      Forall _ ns t -> go (qs ++ map getUnique ns) t
      Fun _ onts _  -> (qs, [ (getUnique <$> mn, t) | MkOptionallyNamedType _ mn t <- onts ])
      _             -> (qs, [])

-- | Check the action of a regulative @MUST@\/@MAY@\/@SHANT@\/@DO@ clause
-- against the action type declared in the contract's
-- @DEONTIC \<Party\> \<Action\>@ signature.
--
-- This is 'checkPattern' specialised to 'ExpectRegulativeActionContext', with
-- one difference that is the whole point of
-- @specs\/todo\/PATTERN-REFERENCE-RULE-SPEC.md@: inside this call, and nowhere
-- else, __a bare name in a pattern refers to the thing it names__ (R1). The
-- switch is 'CheckEnv.actionPatternPos', which 'inferPattern' reads.
--
-- __Why a name has to refer here.__ An action is parsed as an ordinary
-- pattern, the same production @CONSIDER … WHEN@ uses, so a bare name became a
-- /fresh binder/ matching anything. At the head that was a wildcard for every
-- action of the declared type, because a fresh name unifies with any type and
-- the declared type caught nothing. In an argument slot, given
--
-- > GIVEN price IS A NUMBER
-- > PARTY Buyer MUST `pay invoice` price WITHIN 30
--
-- the @price@ in the action was a NEW name matching /any/ amount, the @GIVEN@
-- was silently shadowed, the file checked clean, and the only observable was a
-- wrong verdict — a payment of 1 fulfilled an obligation to pay @price@
-- (§2 of the spec; upstream smucclaw\/l4-ide#955).
--
-- The resolution order is 'actionNameReading'. Head and argument share it, so
-- the two positions cannot drift apart; the only thing the head does
-- differently is not draw the R5 notice (see 'AtActionHead').
--
-- What still binds a fresh name: a name that resolves to nothing at all, and —
-- __in an argument slot only__ — a name that resolves only to a record
-- /selector/, as in @Pay Alice \`Ms Ng\` amount@ where @amount@ is the action's
-- own field name. That spelling is the established "name the slot you are
-- filling" idiom (spec Appendix A.4); a selector is a function and can never
-- be the intended value in an action slot. At the HEAD a selector-spelled name
-- stays a reference and fails the head's declared type: see
-- 'actionNameReading'.
--
-- A name in an argument slot that is a field of the action as well as a
-- function (the prelude's @sum@, a function of the file) has the function as
-- its only meaning besides the field, since the field is a placeholder there.
-- It is then refused as a function that cannot be compared, once however many
-- functions there are: see 'actionArgumentFunctions'.
--
-- __The action type the rule is given.__ The pattern is unified with @actionT@,
-- the action of the rule, and nothing else. When the type the rule is expected to
-- have says what its action type is ('givenActionType'), the head fills a slot of
-- that type: @given@. A constructor at the head is unified with it before its
-- arguments are read, all or nothing ('givenToHead'), so that the place an
-- argument fills is known by what the type says of its parameter, and a head
-- that does not fit the type is left to the check that follows, which reports it
-- as it does where @given@ is not known.
checkActionPattern :: Pattern Name -> Type' Resolved -> Maybe (Type' Resolved) -> Check (Pattern Resolved, [CheckInfo])
checkActionPattern action actionT given =
  enterActionPattern $
    checkPatternAt (Just (fromMaybe actionT given)) ExpectRegulativeActionContext action actionT
      `afterIfClean` \ _ -> warnDropExactly action

-- | How a bare name written in a regulative action pattern reads (R1).
data ActionNameReading
  = ReadsAsConstructor
    -- ^ A data constructor candidate and nothing else: constructor-pattern
    -- semantics, unchanged. This keeps plain-enum actions on their existing
    -- path.
  | ReadsAsConstructorShadowingTerm
    -- ^ A data constructor candidate /and/ a value of the same name. The
    -- pattern reading is still the constructor, exactly as before — but the
    -- two readings of the name now differ, because @EXACTLY n@ evaluates @n@
    -- as an expression and gets the value. Told apart from 'ReadsAsConstructor'
    -- for one purpose: 'exactlyReplacement' must not advise dropping a keyword
    -- whose removal would swap one reading for the other.
  | ReadsAsLexicalReference
    -- ^ A lexical local — a @GIVEN@, a lambda parameter, a @WHERE@\/@LET@
    -- local, an outer action's binder, a @CONSIDER@ or @EVERY@ variable.
    -- Unambiguously a reference; draws no notice.
  | ReadsAsOuterReference
    -- ^ Some other in-scope term that is not a selector: a same-module
    -- top-level, a section-level binder, an @ASSUME@d term, an imported name.
    -- Also a reference — the rule is uniform, @a pattern name never silently
    -- shadows anything in scope@ — but it draws the R5 notice in argument
    -- position. The notice names what the reference resolved to, which is
    -- known only once it has: a name that has several meanings is resolved by
    -- type.
  | ReadsAsBinder
    -- ^ Nothing in scope, or only selectors: a genuine fresh wildcard.

-- | R1's resolution table, for a nullary @PatApp@ in a regulative action.
--
-- 'TermKind' alone is __not__ the lexical\/global discriminator: a @WHERE@
-- local and a top-level @MEANS@ are both 'Computable'. 'CheckEnv.localBindings'
-- is, because 'extendKnownMany' marks its bindings there and
-- 'extendKnownGlobalMany' does not. 'TermKind' is used only for the two
-- carve-outs: 'Constructor' (row 1) and 'Selector'\/'ComputedSelector'
-- (row 4).
--
-- __The selector carve-out is an ARGUMENT-position rule.__ It has to be, and
-- the review of 2026-09-16 found out why: at the HEAD, base's rule
-- ('namesNonConstructorTerm', @34a7c1c5@) counted a selector as a term, so
-- @PARTY Buyer MUST amount@ — where @amount@ is a field of the action's own
-- record — was a reference and failed the head's declared type. Carving
-- selectors out there instead made it a fresh name at the head, which matches
-- EVERY action: an obligation discharged by an unrelated act, silently. So the
-- carve-out applies where its evidence was gathered (26 argument-position
-- wildcards, spec Appendix A.4) and nowhere else.
actionNameReading :: Name -> Check ActionNameReading
actionNameReading n = do
  pos     <- asks (.actionPatternPos)
  options <- lookupRawNameInEnvironment (rawName n)
  locals  <- asks (.localBindings)
  let terms = [ (u, o, tk) | (u, o, KnownTerm _ tk) <- options ]
      isSelector tk = tk == Selector || tk == ComputedSelector
      carvedOut tk = tk == Constructor || (pos == InActionArgument && isSelector tk)
      values = [ (u, o) | (u, o, tk) <- terms, not (carvedOut tk) ]
  pure $
    if any (\ (_, _, tk) -> tk == Constructor) terms
      then if null values then ReadsAsConstructor else ReadsAsConstructorShadowingTerm
      else case values of
        []            -> ReadsAsBinder
        _ : _
          | any (\ (u, _) -> Set.member u locals) values -> ReadsAsLexicalReference
          | otherwise                                    -> ReadsAsOuterReference

-- | The meanings a name has in an action argument, other than a field selector
-- or a constructor, when there is at least one and every one of them is a
-- function; else none. See 'inferPatternAt', where it is read.
actionArgumentFunctions :: Name -> Check [(Unique, Name, Type' Resolved, TermKind)]
actionArgumentFunctions n = do
  options <- lookupRawNameInEnvironment (rawName n)
  locals  <- asks (.localBindings)
  placeholders <- asks (.keptPlaceholders)
  let candidates =
        [ (u, o, t, tk)
        | (u, o, KnownTerm t tk) <- options
        , tk `notElem` [Constructor, Selector, ComputedSelector]
        ]
      -- A lexical local takes absolute priority over a top-level or imported
      -- binding of the name ('resolveTermFilteredIn'), so where there is one
      -- the others are not meanings of the name here. The exception is the
      -- placeholder that an earlier action of the rule kept
      -- ('CheckEnv.keptPlaceholders'): it is not counted among those locals,
      -- and stays among the meanings where there is one, as it does there.
      lexical = [ c | c@(u, _, _, _) <- candidates, u `Set.member` locals, not (u `Set.member` placeholders) ]
      meanings
        | null lexical = candidates
        | otherwise    = [ c | c@(u, _, _, _) <- candidates, u `Set.member` locals ]
  allFunctions <- and <$> traverse (\ (_, _, t, _) -> isFunctionTypeNow t) meanings
  pure (if not (null meanings) && allFunctions then meanings else [])

-- | Run a computation with the field selectors of this name out of the
-- environment, so that nothing in it resolves the name to one.
withoutSelectorsNamed :: Name -> Check a -> Check a
withoutSelectorsNamed n act = do
  options <- lookupRawNameInEnvironment (rawName n)
  let selectors = [ u | (u, _, KnownTerm _ tk) <- options, tk == Selector || tk == ComputedSelector ]
  if null selectors
    then act
    else local (hide selectors) act
  where
    hide :: [Unique] -> CheckEnv -> CheckEnv
    hide selectors env =
      env & #environment %~ Map.adjust (filter (`notElem` selectors)) (rawName n)

-- | Read a pattern as the expression it is spelled like, for R1's applied
-- form. Total except for @FOLLOWED BY@ ('PatCons'), which it does not map to the
-- expression's 'Cons': an application of a name that refers to something to a
-- pattern @FOLLOWED BY@, such as @(sumList (price FOLLOWED BY ns))@, is then
-- not read as an expression, and is refused (spec, Limits of this change).
--
-- An application written with @OF@ is the 'App' that the expression parser
-- makes of the same text, and is read as the application it says whatever its
-- head's type is called ('ofKeywordWritten'). A name followed by items without
-- @OF@ is a 'Phrase' of them, as the expression parser makes of it, so that the
-- type checker reads it as it reads that text in an expression
-- ('phraseOutcome'): in @(price plus 50)@ the rule @_ plus _@ is called,
-- and a name with no rule word after it is applied to what follows when it is
-- a function.
patternAsExpr :: Pattern Name -> Maybe (Expr Name)
patternAsExpr = \ case
  PatVar ann v      -> Just (Var ann v)
  PatLit ann l      -> Just (Lit ann l)
  PatExpr _ e       -> Just e
  PatApp ann v []   -> Just (Var (soleHoleAnno ann) v)
  PatApp ann v ps
    | ofKeywordWritten ann -> App ann v <$> traverse patternAsExpr ps
    | otherwise -> do
        args <- traverse patternAsExpr ps
        let items = Var (mkAnno [mkHoleWithSrcRange v]) v : args
        pure (Phrase (phraseAnno ann items) items)
  PatCons{}         -> Nothing

{- Note [Hole arity of a synthesised reference]
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
'flattenConcreteNodes' walks a node's annotation and fills each 'AnnoHole' from
that node's children, one child per hole in order. A hole with no child left to
fill it is an error ('InsufficientHoleFit'). So an annotation may only be moved
onto a constructor with the SAME number of annotated fields as the one it came
from.

R1 moves annotations across exactly that boundary: it rewrites @PatApp ann n []@
into a 'PatExpr' holding a reference, and the constructors do not agree.
'L4.Parser.nameAsPatApp' builds TWO holes — one for the name, one for the
(always empty) argument list — while 'PatExpr' and 'Var' have one field each.
Reusing @ann@ verbatim on either leaves the second hole unfilled.

__It fails silently, which is the reason for the note.__ Nothing in @l4 check@,
@l4 run@, the evaluator or exactprint walks the /checked/ AST's annotations, so
a broken annotation costs nothing on any path with an exit code. The one
consumer is the LSP's type-checked semantic tokens, and its rule turns the error
into 'Nothing' — which means no tokens for the WHOLE file, no diagnostic, and
an editor that silently falls back to parser-level highlighting
('LSP.L4.Rules.TypeCheckedSemanticTokens'). The corpus witness is
@jl4/examples/lsp/semantic-tokens/every.l4@, whose golden is the only one that
covers a regulative rule at this phase.

The helpers below are the fix, and they split the tokens so that each one
is emitted exactly once: the wrapper contributes nothing and delegates, the
inner node keeps every concrete token it had. 'phraseAnno' does the same for an
applied pattern read as a phrase: the phrase keeps the tokens and has one hole,
for its items. -}

-- | The annotation for a synthesised /wrapper/: one hole and no concrete
-- tokens of its own, keeping the range and extra of the node it replaces. Its
-- single child carries the tokens. See Note [Hole arity of a synthesised
-- reference].
wrapperAnno :: Anno -> Anno
wrapperAnno ann =
  fixAnnoSrcRange
    Anno
      { extra   = ann.extra
      , range   = ann.range
      , payload = [mkHoleWithSrcRangeHint ann.range]
      }

-- | Keep every concrete token and the FIRST hole, dropping later holes. Only
-- for moving a @PatApp n []@ annotation onto a one-field node: the hole that
-- goes is the empty argument list, which has no tokens to lose. See
-- Note [Hole arity of a synthesised reference].
soleHoleAnno :: Anno -> Anno
soleHoleAnno ann =
  fixAnnoSrcRange
    Anno
      { extra   = ann.extra
      , range   = ann.range
      , payload = go ann.payload
      }
  where
    go [] = []
    go (e@(AnnoHole _) : rest) = e : filter (not . isHole) rest
    go (e : rest)              = e : go rest

    isHole (AnnoHole _) = True
    isHole _            = False

-- | The annotation for the 'Phrase' that an applied pattern is read as: every
-- concrete token the pattern's own annotation has, such as the brackets, and
-- one hole, for the items, where the pattern had two, for its name and for its
-- arguments. The hole's range is that of all the items. See Note [Hole arity
-- of a synthesised reference].
phraseAnno :: Anno -> [Expr Name] -> Anno
phraseAnno ann items =
  fixAnnoSrcRange
    Anno
      { extra   = ann.extra
      , range   = ann.range
      , payload = go ann.payload
      }
  where
    go [] = []
    go (AnnoHole _ : rest) = mkHoleWithSrcRange items : filter (not . isHole) rest
    go (e : rest)          = e : go rest

    isHole (AnnoHole _) = True
    isHole _            = False

-- | Run a check as the __head__ of a regulative action pattern (R1 on, R5 off).
enterActionPattern :: Check a -> Check a
enterActionPattern = local (\ env -> env { actionPatternPos = AtActionHead })

-- | Step one level inward in a pattern: the head's arguments, and everything
-- below them, are argument positions (R1 on, R5 on). A no-op outside an
-- action pattern, which is what keeps @CONSIDER@ on its old behaviour (R6).
descendActionPattern :: Check a -> Check a
descendActionPattern = local $ \ env -> case env.actionPatternPos of
  NotInActionPattern -> env
  _                  -> env { actionPatternPos = InActionArgument }

-- | Leave the action pattern. Used wherever the checker descends from a
-- pattern into an /expression/: an expression may contain a @CONSIDER@ of its
-- own, and that @CONSIDER@'s branch patterns are ordinary patterns, not action
-- patterns.
leaveActionPattern :: Check a -> Check a
leaveActionPattern = local (\ env -> env { actionPatternPos = NotInActionPattern })

-- | Is the checker inside a regulative action pattern at all?
inActionPattern :: Check Bool
inActionPattern = (/= NotInActionPattern) <$> asks (.actionPatternPos)

-- | The WAITUNTILs that no row of patterns matches, as rows of patterns, less
-- those that a row already reported as missing would match.
--
-- A WAITUNTIL is an event that nobody acted in: its party and its action are
-- none of the values of the event's party and action types. So a pattern
-- @EVENT party action time@ matches one only where it takes both as names, and
-- rows with an EVENT for every party, or for every action, leave it out. No
-- type lists it, so neither analysis of missing branches can.
--
-- Each EVENT that names a party or an action, at any depth of a row, gives one
-- candidate: the row with a WAITUNTIL there and every name in it open. It is
-- missing when no row can match it ('canMatch'). That reads only the rows, so
-- it answers where both analyses stand down: parties of a type declared in
-- another module, or written with EXACTLY.
--
-- In the rows returned, a WAITUNTIL is an application of 'waitUntilRef' to its
-- time, which is no pattern of the language: 'prettyMissingPattern' writes it
-- as one that is.
missingWaitUntils :: [[Pattern Resolved]] -> [[Pattern Resolved]] -> [[Pattern Resolved]]
missingWaitUntils rows reported =
  mostGeneral
    [ candidate
    | candidate <- nubOrdOn (map (prettyMissingPattern True)) (concatMap withWaitUntil rows)
    , not (any (and . zipWith canMatch candidate) (rows <> reported))
    ]
  where
    withWaitUntil = putWaitUntil \ party action _ ->
      if isOpen party && isOpen action then Nothing else Just (PatVar emptyAnno underscoreRef)

-- | The candidates that no other candidate covers, and of two that cover each
-- other the first, so that a warning does not ask for @1@ beside @_@ in the
-- same place: the second branch would then be redundant.
mostGeneral :: [[Pattern Resolved]] -> [[Pattern Resolved]]
mostGeneral candidates =
  [ c
  | (i, c) <- indexed
  , not (or [ coversRow c' c && (j < i || not (coversRow c c')) | (j, c') <- indexed, j /= i ])
  ]
  where
    indexed = zip [0 :: Int ..] candidates
    coversRow general specific =
      length general == length specific && and (zipWith covers general specific)

-- | Whether every value the second pattern matches is matched by the first.
-- 'False' where that is not plain from the two, so that both are kept.
covers :: Pattern Resolved -> Pattern Resolved -> Bool
covers general specific = case (general, specific) of
  (PatVar {}, _) -> True
  (PatApp _ c ps, PatApp _ c' ps') ->
    c `sameResolved` c' && length ps == length ps' && and (zipWith covers ps ps')
  (PatCons _ p ps, PatCons _ p' ps') -> covers p p' && covers ps ps'
  (PatLit _ l, PatLit _ l') -> litKey l == litKey l'
  _ -> False

-- | The branches of a CONSIDER that match a WAITUNTIL no branch above them
-- matches, so that they are of use whatever else is above them: after a branch
-- for every party, @WHEN EVENT party action 5@ is what @WAITUNTIL 5@ gets.
takingWaitUntil :: [Branch Resolved] -> [Branch Resolved]
takingWaitUntil rbranches =
  [ b
  | (b, above) <- zip rbranches (List.inits [ branchRow lhs | MkBranch _ lhs _ <- rbranches ])
  , let MkBranch _ lhs _ = b
  , candidate <- taken (branchRow lhs)
  , not (any (and . zipWith canMatch candidate) above)
  ]
  where
    taken = putWaitUntil \ party action at ->
      if isOpen party && isOpen action then Just at else Nothing

-- | Every way to put a WAITUNTIL in the place of one EVENT of these patterns,
-- with every name in them open. The function has the EVENT's party, action and
-- time, and gives the time of the WAITUNTIL, or 'Nothing' to leave it alone.
putWaitUntil :: (Pattern Resolved -> Pattern Resolved -> Pattern Resolved -> Maybe (Pattern Resolved)) -> [Pattern Resolved] -> [[Pattern Resolved]]
putWaitUntil timeFor = inRow
  where
    inRow ps =
      [ map open before <> [p'] <> map open after
      | (before, p : after) <- zip (List.inits ps) (List.tails ps)
      , p' <- inPlace p
      ]

    inPlace = \ case
      PatApp _ c [party, action, at]
        | c `sameResolved` eventCRef
        , Just at' <- timeFor party action at -> [PatApp emptyAnno waitUntilRef [open at']]
      PatApp _ c ps  -> PatApp emptyAnno c <$> inRow ps
      PatCons _ p ps -> [ PatCons emptyAnno p' ps' | [p', ps'] <- inRow [p, ps] ]
      _              -> []

    open = \ case
      PatVar {}      -> wildcard
      PatApp _ c ps  -> PatApp emptyAnno c (map open ps)
      PatCons _ p ps -> PatCons emptyAnno (open p) (open ps)
      p              -> p

    wildcard = PatVar emptyAnno underscoreRef

-- | Whether a pattern may match a candidate of 'putWaitUntil', which comes
-- first. A name in the candidate stands for one value that no row spells out,
-- so a number or a piece of text does not match it. Where the pattern names a
-- constructor or has an EXACTLY and the candidate a name, it may: a WAITUNTIL
-- that is missing only for some values of another input is not reported, since
-- no warning is better than a wrong one.
canMatch :: Pattern Resolved -> Pattern Resolved -> Bool
canMatch candidate pat = case (candidate, pat) of
  (_, PatVar {}) -> True
  (PatApp _ w [at], PatApp _ c [party, action, at'])
    | w `sameResolved` waitUntilRef, c `sameResolved` eventCRef
    -> isOpen party && isOpen action && canMatch at at'
  (PatApp _ c ps, PatApp _ c' ps')
    -> c `sameResolved` c' && length ps == length ps' && and (zipWith canMatch ps ps')
  (PatCons _ p ps, PatCons _ p' ps') -> canMatch p p' && canMatch ps ps'
  (PatCons {}, PatApp a c [p', ps']) | getUnique c == consUnique -> canMatch candidate (PatCons a p' ps')
  (PatLit _ l, PatLit _ l') -> litKey l == litKey l'
  (PatVar {}, PatLit {}) -> False
  (PatVar {}, _) -> True
  (PatExpr {}, _) -> True
  (_, PatExpr {}) -> True
  _ -> False

-- | Whether a pattern is a name, which matches anything.
isOpen :: Pattern Resolved -> Bool
isOpen = \ case
  PatVar {} -> True
  _ -> False

-- | The branches of a CONSIDER as rows of 'missingWaitUntils'.
branchRow :: BranchLhs Resolved -> [Pattern Resolved]
branchRow = \ case
  When _ p     -> [p]
  Otherwise {} -> [PatVar emptyAnno underscoreRef]

-- | Missing branches of a CONSIDER, with one for a WAITUNTIL that neither the
-- branches nor these match ('missingWaitUntils').
andWaitUntil :: [Branch Resolved] -> [BranchLhs Resolved] -> [BranchLhs Resolved]
andWaitUntil rbranches missing =
  missing <> [ When emptyAnno p | [p] <- missingWaitUntils [ branchRow lhs | MkBranch _ lhs _ <- rbranches ] (map branchRow missing) ]

-- | Warns about a CONSIDER of an event's party, or of its action, that is the
-- whole body of the branch that names them, @WHEN EVENT party action time THEN
-- CONSIDER party …@, and has no branch that matches anything. That branch
-- matches a WAITUNTIL, whose party and action no other pattern matches
-- ('missingWaitUntils'). Anywhere else in the body a test may have ruled a
-- WAITUNTIL out first, so nothing is said there. A number or a piece of text
-- among the branches already asks for an OTHERWISE.
warnWaitUntilPart :: Branch Name -> Branch Resolved -> Check ()
warnWaitUntilPart (MkBranch _ _ written) = \ case
  MkBranch _ (When _ (PatApp _ c [PatVar _ party, PatVar _ action, _])) (Consider _ (Var _ r) inner)
    | c `sameResolved` eventCRef
    , Just part <- List.lookup (getUnique r) [(getUnique party, neverMatchesPartyRef), (getUnique action, neverMatchesActRef)]
    , not (any (any matchesPart . branchRow) [ lhs | MkBranch _ lhs _ <- inner ])
    -> errorContext (WhileCheckingExpression written) do
         inNonexhaustive <- asks (.inNonexhaustiveDecide)
         unless inNonexhaustive do
           addWarning (PatternMatchesMissing [When emptyAnno (PatApp emptyAnno part [])] False)
  _ -> pure ()
  where
    matchesPart = \ case
      PatVar {} -> True
      PatLit {} -> True
      _ -> False

-- | Build the exhaustiveness oracle: a map from a type's 'Unique' to the list
-- of its data constructors.
--
-- This is sourced from 'entityInfo' rather than the frame-local
-- 'declareDeclarations' map, because 'entityInfo' is the cumulative,
-- cross-module-unioned, builtin-inclusive table of everything in scope. Sourcing
-- the oracle from here is what lets 'checkConsider' see the constructors of:
--
--   * enums imported from another module ('declareDeclarations' is reset to
--     'Map.empty' at the import boundary, but 'entityInfo' is unioned there);
--   * enums @DECLARE@d in an enclosing @WHERE@/@LET@ block ('declareDeclarations'
--     is replaced per scope, but 'entityInfo' is only ever extended); and
--   * builtin sum types such as @BOOLEAN@ (whose @TRUE@/@FALSE@ live in
--     'entityInfo' as @'KnownTerm' _ 'Constructor'@ and were never in
--     'declareDeclarations' at all).
--
-- Each constructor is reconstructed as its definition 'Resolved' (@'Def' u name@)
-- straight from the 'entityInfo' entry — same 'Unique', same 'Name' the checker
-- assigned — so the output has exactly the same shape and keying
-- (type-head 'Unique' -> ['Resolved']) that the previous declares-based lookup
-- produced, leaving 'concretizeInfo' and its analysis unchanged.
--
-- @'Map.fromListWith' ('flip' ('<>'))@ over the 'Unique'-ordered entity map keeps
-- each type's constructors in ascending-'Unique' (i.e. declaration) order, so the
-- rendered missing/redundant sets are deterministic.
--
-- @LIST@ gets its complete constructor pair @[EMPTY, cons]@ INJECTED rather
-- than scanned: @cons@ is (rightly) tagged 'Computable' in 'entityInfo' —
-- prelude applies it in expression position — so the scan alone would yield
-- the partial set @[EMPTY]@ and mis-report. The injection is sound because
-- the guard model already speaks cons natively: 'desugarBranches' desugars
-- every @FOLLOWED BY@ pattern to a guard carrying 'consRef'/'consUnique',
-- and all downstream consumers compare oracle entries by 'getUnique' (and
-- render by 'getName') only.
constructorsInScopeFromEntityInfo :: EntityInfo -> Map Unique [Resolved]
constructorsInScopeFromEntityInfo ei =
  Map.insert listUnique [emptyRef, consRef] $
    Map.withoutKeys
      ( Map.fromListWith (flip (<>))
          [ (tyUnique, [Def ctorUnq ctorNm])
          | (ctorUnq, (ctorNm, KnownTerm ctorTy Constructor)) <- Map.toList ei
          , Just tyUnique <- [resultTypeHeadUnique ctorTy]
          ]
      )
      builtinNonExhaustiveTypeUniques

-- | Builtin sum types over which we deliberately do NOT perform exhaustiveness
-- checking:
--
--   * @CONTRACT@ — PERMANENT by design: the regulative\/deontic values form an
--     open sum. Only @FULFILLED@ has a pattern form; the obligation\/operator
--     values have none, and the regulative core matches contract values
--     partially on purpose. ANY oracle set here would be unsound in both
--     directions (flag load-bearing partial matches as incomplete, certify
--     unmatchable cases as covered).
--
-- @EVENT@ USED to be excluded here too, but only because the type name @EVENT@
-- was shadowed by its own term constructor in 'initialEnvironment', making
-- event-typed annotations unwritable. Now that the shadowing is fixed (both
-- uniques share the one key), @EVENT@ is checked like any other sum type: its
-- scanned set is the sole @event@ constructor (@WAITUNTIL@ is 'Computable' and
-- delegates to it), which is COMPLETE, so the check is sound. See issue #905.
--
-- @MAYBE@ and @EITHER@ have COMPLETE, all-'Constructor' sets
-- (@nothing@/@just@, @left@/@right@) and ARE checked. @BOOLEAN@ likewise
-- (@TRUE@/@FALSE@). @LIST@ is checked via the injected pair — see
-- 'constructorsInScopeFromEntityInfo'.
builtinNonExhaustiveTypeUniques :: Set Unique
builtinNonExhaustiveTypeUniques =
  Set.fromList [contractUnique]

-- | The 'Unique' of the head of a constructor's result type: strip any leading
-- 'Forall' (type parameters) and 'Fun' (constructor arguments), then take the
-- head of the resulting type application. 'Nothing' for a type with no
-- constructor-bearing head (should not occur for a well-formed constructor).
resultTypeHeadUnique :: Type' Resolved -> Maybe Unique
resultTypeHeadUnique = \ case
  Forall _ _ t -> resultTypeHeadUnique t
  Fun _ _ t    -> resultTypeHeadUnique t
  TyApp _ r _  -> Just (getUnique r)
  _            -> Nothing

-- | The number of argument (selector) positions of a constructor, per its
-- 'entityInfo' entry. Used to pad synthesized missing-branch suggestions
-- with one underscore wildcard per argument, so the rendered branch is
-- valid, pasteable L4 (a bare non-nullary constructor would be a type
-- error). Yields 0 for anything that is not a known constructor.
constructorArity :: EntityInfo -> Resolved -> Int
constructorArity ei r = case Map.lookup (getUnique r) ei of
  Just (_, KnownTerm ty Constructor) -> countArgs ty
  _ -> 0
  where
    countArgs = \ case
      Forall _ _ t -> countArgs t
      Fun _ args t -> length args + countArgs t
      _            -> 0

-- | Type-check a @CONSIDER@ and run the pattern-match analysis
-- (missing branches, redundant branches) over its arms.
--
-- Numbers, pieces of text and @EXACTLY@ are read as the clauses of a
-- multi-clause group read them, so that a rule warns alike written either way
-- (GANDER, 2026-10-09): each arm is classified ('columnVerdict') against the
-- scrutinee's type, with the scrutinee as the input; a number or a piece of
-- text is one value ('LitGuard'), and the analysis runs in the clauses' two
-- tiers ('literalTiers'). An arm whose @EXACTLY@ the analysis cannot read
-- counts for nothing over a number, a piece of text or a date, and stands the
-- analysis down over any other type; an @EXACTLY@ whose expression mentions a
-- name the scrutinee mentions stands it down too. A missing case over a
-- number or a piece of text is suggested as @OTHERWISE@, a keyed one as
-- @WHEN@ with the key as the arms spell it; a repeated key (@1@ after
-- @1.0@) is a redundant arm.
--
-- A CONSIDER that 'L4.Parser.matchClauses' generated from the clauses of a
-- multi-clause group ('PmConsider') is reported in the drafter's terms. A
-- pattern of the wrong type is about an input of the group, not about "the
-- expression being matched", which is a name the drafter may never have
-- written. And its missing-branch warning is left to 'checkClauseMatrix',
-- which reads the clauses as written: the generated CONSIDERs are partial by
-- construction (only the last clause's has no OTHERWISE), so warning on them
-- would name WHEN branches nobody wrote, at no location. Only the generated
-- ones are silenced, by the mark on the node: a CONSIDER the drafter wrote
-- inside any clause's body is checked like any other. (A one-clause group's
-- warnings are only withdrawn once the matrix has answered; see
-- 'settleOneClause'.) Their redundant branches are never reported either:
-- the only branch of theirs that can be redundant is the OTHERWISE they were given.
checkConsider :: ExpectationContext -> Anno -> Expr Name -> [Branch Name] -> Type' Resolved -> Check (Expr Resolved)
checkConsider ec ann e branches t = do
  (re, te) <- inferExpr e
  let generated = view annPmSynthetic ann
      patternEc = case generated of
        Just (PmConsider g col declared) -> ExpectClauseInputContext g.groupHead col declared
        _ -> ExpectPatternScrutineeContext re
      -- A group of two clauses or more: the generated CONSIDERs are partial
      -- by construction, so their missing branches are not missing clauses.
      -- A one-clause group's are, and are reported here; 'settleOneClause'
      -- withdraws them when 'checkClauseMatrix' reaches its own verdict.
      leftToClauseMatrix = case generated of
        Just (PmConsider g _ _) -> g.clauseCount >= 2
        _ -> False
  rbranches <- traverse (checkBranch ec patternEc te t) branches
  ei <- asks (.entityInfo)
  caps <- asks (.listCaps)
  let cl = constructorsInScopeFromEntityInfo ei
  -- We need to apply the current substitution to resolve any inference variables.
  resolvedTe <- applySubst te
  -- The arms' nested types, resolved as far as the substitution goes, for
  -- 'columnVerdict' to read, as 'checkClauseMatrix' resolves the clauses'.
  -- Nothing here extends the substitution, so one snapshot serves every arm,
  -- and an arm is resolved as 'columnVerdict' reads it ('substituteInfVars').
  subst <- use #substitution
  let armPatterns = flip map rbranches \ case
        MkBranch _ (When _ p) _ -> Just ((gplate @(Type' Resolved) %~ substituteInfVars subst) p)
        MkBranch _ (Otherwise {}) _ -> Nothing
      scrutineeName = case re of
        Var _ x -> Just x
        _ -> Nothing
      mentionsScrutinee r = any (sameResolved r) (toList re)
      verdicts = map (maybe ClauseCounts (columnVerdict ei cl resolvedTe scrutineeName mentionsScrutinee)) armPatterns
      counted = [ b | (b, ClauseCounts) <- zip rbranches verdicts ]
  (scrutVar, pt) <- desugarBranches re counted
  let spellings = literalSpellings [ p | MkBranch _ (When _ p) _ <- counted ]
      render uncovered =
        map respellArm $
          nubOrdOn (fmap getUnique) $
            concatMap (expandToPattern (constructorArity ei) scrutVar) uncovered
      respellArm = \ case
        When a p -> When a (respellLiterals spellings p)
        o -> o
      rankArm ranks = \ case
        When _ p -> ranks p
        Otherwise {} -> [maxBound]
      analysis = do
        guard (BailGroup `notElem` verdicts)
        rows <- flattenPatTree pt
        -- A CONSIDER written by hand lists its first branches past the cap; one
        -- a group of clauses compiled to leaves a missing case to the group.
        let overflow = caps.firstListed <$ guard (isNothing generated)
        pure (literalTiers caps cl (ClauseCoversNothing `elem` verdicts) overflow render rankArm rows)
      (missing, onlyFirst, overCap, redundant) = case analysis of
        Just (Just (missingArms, more, redundantArms), _) -> (missingArms, more, False, redundantArms)
        Just (Nothing, redundantArms) -> ([], False, True, redundantArms)
        Nothing -> ([], False, False, [])
      -- A WAITUNTIL is found from the branches alone, so it is added where
      -- the analysis stands down too; not to a list cut at the first few,
      -- which says how many of the listed are first, and not where no list
      -- fitted under the cap, where alone it would read as every branch
      -- still needed.
      missingAll
        | onlyFirst || overCap = missing
        | otherwise = andWaitUntil rbranches missing
      -- A branch that only a WAITUNTIL reaches is of use.
      redundantAll = filter (`notElem` takingWaitUntil rbranches) redundant

  inNonexhaustive <- asks (.inNonexhaustiveDecide)
  -- Inside an @nonexhaustive-decorated definition only the MISSING-branch warning
  -- is silenced; redundancy is a bug regardless of intended partiality.
  unless (inNonexhaustive || leftToClauseMatrix || null missingAll) do
    addWarning $ PatternMatchesMissing missingAll onlyFirst
  -- A CONSIDER the clauses compiled to is @WHEN p@ and an OTHERWISE for the
  -- clauses after it, which nobody wrote, and which nothing reaches when @p@
  -- is a new name. That finding is about the clauses, and
  -- 'warnUnreachableClauses' makes it in their terms.
  unless (null redundantAll || isJust generated) do
    addWarning $ PatternMatchRedundant redundantAll

  -- A CONSIDER a multi-clause group compiles to sees only its own clause, so
  -- it leaves this hint to the group ('checkClauseMatrix').
  unless (isJust generated) $
    hintSuspiciousBinders cl resolvedTe rbranches

  zipWithM_ warnWaitUntilPart branches rbranches
  pure (Consider ann re rbranches)

-- | Infer an application. A type error in an argument names the argument by
-- the given context ('inferOperatorApp'), or else as an input of the function
-- applied. A call of a mixfix rule reaches here as an application of the
-- rule's canonical name, once its phrase is read ('phraseOutcome').
inferApp :: Maybe (Int -> ExpectationContext) -> Anno -> Name -> [Expr Name] -> Check (Expr Resolved, Type' Resolved)
inferApp argContext ann n es = asValue do
  -- We want good type error messages. Therefore, we pursue the
  -- following strategy:
  --
  -- 1. We infer the type of the function and instantiate it.
  --
  -- 2. Then, we introduce fresh variables for the arguments and the result.
  --
  -- 3. Then, we unify the type of the function against a constructed
  -- function type from the generated variables.
  --
  -- 4. At this point, if unification fails, we know that the function
  -- is either not a function at all or expects a different number of
  -- arguments than have been supplied.
  --
  -- 5. If unification succeeds, we can now proceed by *checking* all
  -- arguments of the function against their expected result types.

  -- 1. - 5. Direct inference first; the variadic-construction rescue
  -- (SET-OPERATORS-SPEC §D7.1, "route α") is a biased FALLBACK via
  -- 'orElseKeepAll': it participates only when NO direct resolution of the
  -- call site succeeds, so any program that typechecks without it — e.g. a
  -- same-named function overload outcompeting a same-named constructor —
  -- keeps its meaning verbatim. (A direct resolution that succeeds only
  -- through a binding of a later section that is not inferred yet is no
  -- success: spec §12, FIX D, legalese/l4-ide#1339.) Within the fallback, a record constructor
  -- with exactly one LIST-typed field applied to two or more arguments
  -- collects the arguments into a synthesized List literal:
  -- C OF e1, ..., en  ==>  C OF (LIST e1, ..., en); every other candidate
  -- re-fails exactly as the direct attempt did, preserving error
  -- messages. One-argument applications never rescue (SET OF xs keeps
  -- its wrap-this-list reading), and a synonym-obscured LIST field
  -- misses the rescue rather than guessing.
  --
  -- Note that if there are no arguments, then matchFunTy does not
  -- actually insist on the type t being a function.
  let directApp = do
        -- Definite-incompatibility overload pre-filter (#929): drop
        -- candidates whose parameter types provably cannot match the
        -- arguments' possible result-type heads, BEFORE the per-candidate
        -- fork re-checks every argument subtree. See 'appCandidateFilter'
        -- and 'resolveTermFiltered' for the byte-identity argument. The
        -- other Error-severity diagnostic that can precede it inside
        -- 'inferExpr' is a 'DesugarAnnoRewritingError' of an operator, which
        -- leaves no arguments: every candidate then succeeds, the fork sees
        -- two or more, and appends the fallback anyway.
        (viab, known) <- appCandidateFilter es
        shadowing <- if null es then pure LocalsShadowAll else appliedHeadShadowing
        resolveTermFilteredIn shadowing (const True) viab n \ (rn, pt) -> local known do
          -- A call of a mixfix rule has all its words on its name
          -- ('phraseOutcome'); each word after the first tells of the rule as
          -- the first does.
          for_ (laterWordsOf n) \ r -> traverse_ (addInfoForSrcRange r) (getActual rn ^. annoOf % annInfo)
          t <- datedWaitUntil rn =<< instantiate pt
          (res, rt) <- matchFunTy (fromMaybe (ExpectAppArgContext False rn) argContext) rn t es
          pure (App ann rn res, rt)

      variadicRescue = do
        shadowing <- appliedHeadShadowing
        (rn, pt) <- resolveTermFilteredIn shadowing (const True) (const True) n pure
        t <- instantiate pt
        case t of
          Fun _ [MkOptionallyNamedType _ _ argT] _
            | isConstructorKind rn
            , isListTyCon argT
            -> do
              -- Known limitations, deliberately deferred (adversarial
              -- review 2026-07-18): element-type mismatches inside the
              -- collected arguments surface as "LIST literal" errors
              -- although the source has no LIST literal; and the anno
              -- rebuild drops the OF/comma concrete-syntax tokens from
              -- the typechecked AST (highlighting-only; exactprint reads
              -- the parsed AST and is unaffected).
              let collected = [collectIntoListLiteral es]
              (res, rt) <- matchFunTy (fromMaybe (ExpectAppArgContext False rn) argContext) rn t collected
              pure (App (rebuildMixfixAppAnno ann n collected) rn res, rt)
          _ -> do
              (res, rt) <- matchFunTy (fromMaybe (ExpectAppArgContext False rn) argContext) rn t es
              pure (App ann rn res, rt)

  -- The rescue is asked for only when the head could be such a
  -- constructor ('couldCollectVariadically'), decided before any argument
  -- is checked: otherwise its fallback only checks the arguments a second
  -- time and fails as the direct attempt did (the overload pre-filter of
  -- #929 aside), and a nest of calls with an error at the bottom doubled
  -- its work at every level. Nor is it asked for when an input is written
  -- before the constructor, as in @1 Bag 2@, an infix name that a phrase
  -- reads as @Bag 1 2@ ('phraseOutcome'), or when the constructor's name
  -- has no source range: neither is the spelling @C OF e1, ..., en@ the
  -- rescue is for (pinned by @not-ok/tc/variadic-construction-limits.l4@).
  case es of
    _ : _ : _ | writtenFirst n es -> do
      rescuable <- couldCollectVariadically n
      if rescuable
        then directApp `orElseKeepAll` variadicRescue
        else directApp
    _ -> directApp
  where
    writtenFirst m args = case rangeOf m of
      Just r -> all (\ a -> maybe True (\ ar -> ar.start > r.start) (rangeOf a)) args
      Nothing -> False

-- ----------------------------------------------------------------------------
-- Phrases
-- ----------------------------------------------------------------------------

-- | Could a name of this type be applied to inputs? A function can, and so can
-- a name whose type is not known yet. A name whose type is a synonym of a
-- function type is a function: @GIVEN f IS A Pricer@ with @DECLARE Pricer IS A
-- FUNCTION FROM NUMBER TO NUMBER@. The synonym is looked through with
-- 'pureExpandSynonym', which reads only the environment, as the phrase reader
-- does.
mayBeFunction :: CheckEnv -> Type' Resolved -> Bool
mayBeFunction env = go synonymExpansionFuel
  where
    go :: Int -> Type' Resolved -> Bool
    go fuel = \ case
      Fun {} -> True
      Forall _ _ t -> go fuel t
      InfVar {} -> True
      TyApp _ r targs
        | fuel > 0, Just t <- pureExpandSynonym env r targs -> go (fuel - 1) t
      _ -> False

-- | The shadowing rule for the head of an application with inputs
-- (legalese\/l4-ide#1567; decided by Claude 2026-12-31, pending Meng's review):
-- an input or local whose written type is not a function's does not hide the
-- outside bindings of its name there, and the choice among them is by type.
-- Everywhere else, and where its type is not written, it hides them.
--
-- A definition whose type is one of the type variables it declares itself
-- (@GIVETH AN a@ under its own @GIVEN a IS A TYPE@) is of every type, a
-- function's included: each use says which. 'mayBeFunction' sees only the bare
-- variable under the quantifier, so that is asked here, and not there, where
-- the phrase reader asks too. A variable of the rule around it is one fixed
-- type inside the rule, and no function.
appliedHeadShadowing :: Check LocalShadowing
appliedHeadShadowing = asks \ env ->
  LocalsSpareIfNotApplicable \ t -> ofEveryType env t || mayBeFunction env t
  where
    ofEveryType env = \ case
      Forall _ own body -> oneOf env (map getUnique own) synonymExpansionFuel body
      _                 -> False

    oneOf :: CheckEnv -> [Unique] -> Int -> Type' Resolved -> Bool
    oneOf env own fuel = \ case
      Forall _ more t -> oneOf env (own <> map getUnique more) fuel t
      TyApp _ r targs
        | getUnique r `elem` own -> True
        | fuel > 0, Just t <- pureExpandSynonym env r targs -> oneOf env own (fuel - 1) t
      _ -> False

-- | What a phrase reads as in the scope it is in.
data PhraseOutcome
  = PhraseReads (Expr Name) [SrcRange] [PercentReachChange]
    -- ^ The expression that makes the phrase's calls, where the names are in
    -- it that it reads as opened fields ('CheckEnv.openedPhraseItems'), and
    -- the calls in it whose last input has a @%@ that divided what the call
    -- gives until this release ('PercentReachChanged').
  | PhraseUnreadable CheckError
    -- ^ The phrase reads no way, or more than one: the error that says so.
    -- Nothing inside it is checked, as none of its readings is the one
    -- meant.

-- | Read a phrase in the scope it is in ('L4.TypeCheck.Phrase').
--
-- Scope says what each item can be. A name, not in brackets, can be a word of
-- a mixfix rule in scope that has a word spelled like it. A rule's first word
-- is its name, so a binding deeper than the rule with that spelling
-- ('scopeDepth') hides the rule, as any nearer name hides a further one: a
-- rule's own inputs, and names from @LET@, @WHERE@, @CONSIDER@ and @YIELD@,
-- are deeper than any rule outside them. The rule's later words name nothing,
-- so nothing hides them: a name spelled like one can be that word or that
-- name, and the reading with the most words is the one taken
-- ('L4.TypeCheck.Phrase'). A name can be applied to the items after it when it is
-- a function, when its type is not known yet, or when nothing in scope has it
-- (so that applying it reports that).
--
-- A binary infix rule whose signatures all declare the same fixity
-- (@\@infixl@, @\@infixr@, @\@infix@, 'applyFixityAnnotation') is grouped
-- by it ('PhraseRule'): of two such operators in a row the one of higher
-- priority takes the input between them, and of equal priority the
-- direction decides. Operators of equal priority whose directions do not
-- agree are reported as a clash ('FixityReassociationClash') when every
-- reading kept has one, and an operator whose signatures declare different
-- fixities, read two ways, as a conflict ('FixityConflict'). A rule whose
-- signatures do not all declare a fixity is grouped by nothing, so an
-- unbracketed chain of it is ambiguous, and so is a chain that it shares
-- with operators that clash: a clash is never a reason to prefer a reading.
-- No fixity is applied in a phrase that a rule other than a binary infix
-- one, sharing a word with an operator that declares one, could also read
-- ('fixityApplies'): the fixity of the operators must not take the phrase
-- from that rule without a word said.
--
-- The reading is made into the calls it makes: an application of a name to
-- items, a call of an infix name with the item before it first, or a call of
-- a rule by its canonical name, @_ plus _@, with all the rule's words on that
-- name and its inputs in order, as 'inferApp' takes it. A phrase that reads
-- no way and starts with a name, with no word of a rule in it, is the name
-- applied to the rest, which 'inferApp' reports on as it reports any
-- application.
--
-- Pure, on the environment alone, so that the overload pre-filter can read a
-- phrase argument without checking it ('approxArgHeads').
phraseOutcome :: CheckEnv -> Anno -> [Expr Name] -> PhraseOutcome
phraseOutcome env ann items =
  case readPhrase phraseRules phraseItems of
    OneReading r
      | clash : _ <- readingClashes phraseRules phraseItems r -> PhraseUnreadable (clashError clash)
      | otherwise -> PhraseReads (top (build r)) (fieldsReadIn r) (percentChanges r)
    Ambiguous r1 r2
      | conflict : _ <- conflictsIn [r1, r2] -> PhraseUnreadable conflict
      | clash : _ <- readingClashes phraseRules phraseItems r1
      , _ : _ <- readingClashes phraseRules phraseItems r2 -> PhraseUnreadable (clashError clash)
      | otherwise -> PhraseUnreadable (AmbiguousPhrase (render r1) (render r2))
    NoReading
      | null wordedRules, Just _ <- phraseName =<< listToMaybe items ->
          let applied0 = Applied 0 [1 .. length items - 1]
          in PhraseReads (top (build applied0)) (fieldsReadIn applied0) []
      | otherwise -> PhraseUnreadable (UnreadablePhrase wordedRules hiddenWords)
  where
    itemAt :: Int -> Expr Name
    itemAt k = fromMaybe (Phrase ann []) (listToMaybe (drop k items))

    spellings :: Set RawName
    spellings = Set.fromList [ rawName m | Just m <- map phraseName items ]

    -- The rules in scope with words in the phrase, one per canonical name.
    rulesWithWordsHere :: [(RawName, MixfixInfo, [FunTypeSig])]
    rulesWithWordsHere =
      [ (canon, info, sigs)
      | (canon, sigs@(sig : _)) <- Map.toList env.mixfixRegistry.byCanonicalName
      , Just info <- [sig.mixfixInfo]
      , any (`Set.member` spellings) info.keywords
      ]

    -- Those all of whose words are in it: the rules the phrase can call,
    -- with what their signatures declare about fixity.
    callable :: [(RawName, MixfixInfo, [FunTypeSig], RuleFixity)]
    callable =
      [ (canon, info, sigs, ruleFixity sigs)
      | (canon, info, sigs) <- rulesWithWordsHere
      , all (`Set.member` spellings) info.keywords
      ]

    -- Is fixity applied in this phrase? Not when a rule it can call that is
    -- not a binary infix rule shares a word with one that declares a fixity:
    -- the phrase may be a call of that rule, and no fixity says it is not.
    fixityApplies :: Bool
    fixityApplies = null
      [ ()
      | (_, other, _, _) <- callable
      , not (isBinaryInfixPattern other)
      , (_, operator, _, fx) <- callable
      , fx /= RuleUndeclared
      , any (`elem` operator.keywords) other.keywords
      ]

    rules :: [(RawName, PhraseRule, [FunTypeSig])]
    rules =
      [ (canon, MkPhraseRule info.pattern declared, sigs)
      | (canon, info, sigs, fx) <- callable
      , let declared = case fx of
              RuleDeclared f | fixityApplies -> Just f
              _ -> Nothing
      ]

    phraseRules :: [PhraseRule]
    phraseRules = [ rule | (_, rule, _) <- rules ]

    -- The operator's word and declared fixity of the rule at a place in
    -- 'rules'.
    operatorAt :: Int -> (RawName, Int, FixityDirection)
    operatorAt k = case drop k callable of
      (canon, info, _, fx) : _ ->
        let (prio, dir) = case fx of
              RuleDeclared f -> f
              _ -> (0, FixityNone)
        in (fromMaybe canon (listToMaybe info.keywords), prio, dir)
      [] -> (NormalName "", 0, FixityNone)

    clashError :: (Int, Int) -> CheckError
    clashError (l, r) = FixityReassociationClash ann.range (operatorAt l) (operatorAt r)

    -- The conflicts of fixity among the rules the readings call.
    conflictsIn :: [Reading] -> [CheckError]
    conflictsIn rs =
      [ FixityConflict (fromMaybe canon (listToMaybe info.keywords)) fs
      | fixityApplies
      , (k, (canon, info, _, RuleConflicting fs)) <- zip [0 ..] callable
      , any ((k `elem`) . calledRules) rs
      ]

    calledRules :: Reading -> [Int]
    calledRules = \ case
      Called r _ ins -> r : concatMap calledRules ins
      _ -> []

    wordedRules :: [RawName]
    wordedRules = [ canon | (canon, _, _) <- rulesWithWordsHere ]

    phraseItems :: [PhraseItem]
    phraseItems = map itemOf items

    itemOf :: Expr Name -> PhraseItem
    itemOf e = case phraseName e of
      Nothing -> MkPhraseItem
        { spelling = Nothing, standsAlone = True, wordOf = Set.empty, applies = False, startsAt = startOf e }
      Just m -> let sp = rawName m in MkPhraseItem
        { spelling = Just sp
        , standsAlone = isJust (openingOf e) || not (onlyAWord sp)
        , wordOf = wordOf sp
        , applies = applies sp && not (onlyAWord sp)
        , startsAt = startOf e
        }

    -- Where an item starts, for the layout of a chain of operators.
    startOf :: Expr Name -> Maybe (Int, Int)
    startOf e = (\ r -> (r.start.line, r.start.column)) <$> rangeOf e

    -- The opened field a name in the phrase is, where it is read as a value
    -- ('L4.Desugar.openFields'). As a function applied to the items after
    -- it, or as a word of a rule, the same name is the name in scope, as if
    -- no field were opened: whether it can be either is decided as for any
    -- other name ('applies', 'wordOf').
    openingOf :: Expr Name -> Maybe PhraseOpening
    openingOf e = case e of
      App _ _ [] -> (`Map.lookup` env.openedPhraseItems) =<< rangeOf e
      _ -> Nothing

    -- An item read as a value: the opened field, or the item itself.
    valueAt :: Int -> Expr Name
    valueAt k = case itemAt k of
      e@(App a m []) | Just op <- openingOf e -> openedFieldProjection a op.openedFrom m
      e -> e

    -- Where the names are that a reading takes as opened fields: the items
    -- it reads as values.
    fieldsReadIn :: Reading -> [SrcRange]
    fieldsReadIn r =
      [ range
      | k <- valuesIn r
      , let e = itemAt k
      , isJust (openingOf e)
      , Just range <- [rangeOf e]
      ]
      where
        valuesIn = \ case
          AsItem k -> [k]
          Applied _ as -> as
          InfixName _ x as -> x : as
          Called _ _ ins -> concatMap valuesIn ins

    -- A name that nothing in scope has, but rules have as a word, is that
    -- word and nothing else: in @`myif` TRUE `myelse` 1 `mythen` 2@, with
    -- the words out of order, @myelse@ is no unknown name, and the phrase is
    -- no call of anything.
    onlyAWord :: RawName -> Bool
    onlyAWord sp =
      null (Map.findWithDefault [] sp env.environment)
        && any (\ (_, info, _) -> sp `elem` info.keywords) rulesWithWordsHere

    -- The names in the phrase that are the first word of one of its rules,
    -- where a binding deeper than the rule hides the rule.
    hiddenWords :: [RawName]
    hiddenWords = nubOrd
      [ sp
      | Just m <- map phraseName items
      , let sp = rawName m
      , (_, info, sigs) <- rulesWithWordsHere
      , hides sp info.keywords sigs
      ]

    -- The rules the spelling is a word of, where no deeper binding hides the
    -- rule.
    wordOf :: RawName -> Set Int
    wordOf s = Set.fromList
      [ k
      | (k, (_, rule, sigs)) <- zip [0 ..] rules
      , MixfixKeyword s `elem` rule.pattern
      , not (hides s [ w | MixfixKeyword w <- rule.pattern ] sigs)
      ]

    -- Does a deeper binding of the spelling hide the rule? Only a binding of
    -- its first word does: that word is the rule's name, the others name
    -- nothing.
    hides :: RawName -> [RawName] -> [FunTypeSig] -> Bool
    hides s ws sigs = take 1 ws == [s] && shadowed s sigs

    -- Is the spelling bound deeper than the rule (any of its overloads)?
    shadowed :: RawName -> [FunTypeSig] -> Bool
    shadowed s sigs = any (\ u -> depthOf u > ruleDepth) shadowers
      where
        ruleUniques = Set.fromList [ getUnique r | sig <- sigs, r <- sig.name.names ]
        ruleDepth = maximum (0 : map depthOf (Set.toList ruleUniques))
        shadowers =
          [ u
          | u <- Map.findWithDefault [] s env.environment
          , u `Set.notMember` ruleUniques
          , Just (_, KnownTerm {}) <- [Map.lookup u env.entityInfo]
          ]

    depthOf :: Unique -> Int
    depthOf u = Map.findWithDefault 0 u env.bindingDepths

    applies :: RawName -> Bool
    applies s = case Map.findWithDefault [] s env.environment of
      [] -> True
      us -> any mayApply us
      where
        mayApply u = case Map.lookup u env.entityInfo of
          Just (_, KnownTerm t _) -> mayBeFunction env t
          _ -> False

    build :: Reading -> Expr Name
    build = \ case
      AsItem k -> valueAt k
      Applied h as -> applied h (map valueAt as)
      InfixName f x as -> applied f (valueAt x : map valueAt as)
      Called r ws ins -> case drop r rules of
        (canon, _, _) : _ -> call (calledName canon ws) (map build ins)
        [] -> Phrase ann []

    applied :: Int -> [Expr Name] -> Expr Name
    applied h args = case phraseName (itemAt h) of
      Just m -> call m args
      Nothing -> itemAt h

    -- A call's range is that of everything it was read from, wherever the
    -- function is written among its inputs.
    call :: Name -> [Expr Name] -> Expr Name
    call m args = App callAnno m args
      where
        holes = mkAnno [mkHoleWithSrcRange m, mkHoleWithSrcRange args]
        callAnno = Anno holes.extra (spanning (mapMaybe id (rangeOf m : map rangeOf args))) holes.payload

    spanning :: [SrcRange] -> Maybe SrcRange
    spanning rs = case rs of
      [] -> Nothing
      r : _ -> Just MkSrcRange
        { start = minimum (map (.start) rs)
        , end = maximum (map (.end) rs)
        , length = sum (map (.length) rs)
        , moduleUri = r.moduleUri
        }

    -- A rule's name in a call of it, with all the call's words on it: the
    -- first in its place, the others hidden ('laterWordsOf').
    calledName :: RawName -> [Int] -> Name
    calledName canon ws = m
      where
        MkNamedByKeywords m _ = namedByKeywords (MkName emptyAnno canon) [] (concatMap wordElems ws)

    -- A word's tokens, for the call's name.
    wordElems :: Int -> [AnnoElement]
    wordElems w = case itemAt w of
      App a m [] -> (getAnno m).payload <> [ el | el@AnnoCsn {} <- a.payload ]
      _ -> []

    -- What was written about the phrase as a whole, such as an @\@nlg@, is
    -- about the expression it reads as.
    -- So are the tokens handed to it, written before or after it: the
    -- keyword of an operator it is an operand of, or brackets around it.
    top :: Expr Name -> Expr Name
    top = overAnno \ a ->
      Anno
        (ann.extra <> a.extra)
        (spanning (mapMaybe elemRange before <> maybeToList a.range <> mapMaybe elemRange after))
        (before <> a.payload <> after)
      where
        (before, rest) = span (not . isHole) ann.payload
        after = drop 1 rest
        isHole = \ case
          AnnoHole _ -> True
          _ -> False
        elemRange = \ case
          AnnoCsn _ c | isCsnClusterVisible c -> c.payload.range
          _ -> Nothing

    -- The calls in a reading whose last input is an item with a @%@ written
    -- after it, and that read differently until this release
    -- ('PercentReachChanged'): an application, and a call of a rule that
    -- starts with a word and ends with an input, at the top of the phrase or
    -- as an input of a call of a rule that starts and ends with an input
    -- (an infix call), however deep. Until this release such a @%@ divided
    -- what the call gives. A @%@ after an input of an infix call divided
    -- that input then too, as it does now, and an application inside an
    -- input of any other call, with a @%@ after it, was refused; so nothing
    -- else is warned. A @%@ inside brackets of its own, @inc (50%)@, is
    -- not after the call's last input but inside it, and is not warned.
    percentChanges :: Reading -> [PercentReachChange]
    percentChanges = \ case
      Applied h as@(_ : _) | percentAfter (List.last as) -> [percentChange h (List.last as)]
      Called r ws ins | (_, rule, _) : _ <- drop r rules -> case (rule.pattern, List.reverse rule.pattern) of
        (MixfixKeyword _ : _, MixfixParam _ : _)
          | AsItem l : _ <- List.reverse ins, percentAfter l, f : _ <- List.sort ws -> [percentChange f l]
        (MixfixParam _ : _, MixfixParam _ : _) -> concatMap percentChanges ins
        _ -> []
      _ -> []

    percentAfter :: Int -> Bool
    percentAfter k = case itemAt k of
      Percent a _ -> not (bracketed a)
      _ -> False

    -- The call from the item at @f@ to the one at @l@, which has the @%@.
    percentChange :: Int -> Int -> PercentReachChange
    percentChange f l = MkPercentReachChange
      { range = spanning (mapMaybe (rangeOf . itemAt) [f .. l])
      , nowReads = before <> " (" <> lastInput <> "%)"
      , usedToRead = "(" <> before <> " " <> lastInput <> ")%"
      }
      where
        before = writtenText (map itemAt [f .. l - 1])
        lastInput = case itemAt l of
          Percent _ e -> writtenText [e]
          e -> writtenText [e]

    -- Items as they are written, without comments, and with one space
    -- wherever there was any.
    writtenText :: [Expr Name] -> Text
    writtenText es = case traverse (runExcept . ExactPrint.concreteNodesToTokens) es of
      Right tokss -> joined [ t | t <- concat tokss, not (isTrivia t.payload) ]
      Left _ -> Text.unwords (map prettyLayout es)
      where
        isTrivia = \ case
          Lexer.TSpaces _ -> True
          _ -> False
        joined :: [Lexer.PosToken] -> Text
        joined ts = Text.concat (zipWith (\ prev t -> spaceAfter prev t <> Lexer.displayPosToken t) (Nothing : map Just ts) ts)
        spaceAfter prev t = case prev of
          Just p | p.range.end /= t.range.start -> " "
          _ -> ""

    -- A reading as the phrase written with brackets around each call in it.
    render :: Reading -> Text
    render = go True
      where
        go isTop r = case r of
          AsItem k -> itemText k
          _ -> (if isTop then id else \ t -> "(" <> t <> ")")
                 (Text.unwords (map snd (List.sortOn fst (parts r))))
        parts = \ case
          AsItem k -> [(k, itemText k)]
          Applied h as -> [ (k, itemText k) | k <- h : as ]
          InfixName f x as -> [ (k, itemText k) | k <- f : x : as ]
          Called _ ws ins ->
            [ (w, itemText w) | w <- ws ]
              <> [ (minimum (readingItems i), go False i) | i <- ins ]
        itemText k = prettyLayout (itemAt k)

-- | What the signatures of a mixfix rule declare about its fixity.
data RuleFixity
  = RuleUndeclared
    -- ^ It is not a binary infix rule, or one of its signatures declares no
    -- fixity.
  | RuleDeclared (Int, FixityDirection)
    -- ^ Every signature declares this one.
  | RuleConflicting [(Int, FixityDirection)]
    -- ^ Every signature declares one, and they are not all the same.
  deriving stock (Eq, Show)

-- | The fixity of a rule, from all its signatures (its overloads, imported
-- ones too, as the registry holds them under its canonical name).
ruleFixity :: [FunTypeSig] -> RuleFixity
ruleFixity sigs
  | null infos || any isNothing fixities = RuleUndeclared
  | otherwise = case nubOrd (catMaybes fixities) of
      [f] -> RuleDeclared f
      fs -> RuleConflicting fs
  where
    infos = [ info | sig <- sigs, Just info <- [sig.mixfixInfo], isBinaryInfixPattern info ]
    fixities = map (.fixity) infos

-- | The name an item of a phrase is: a name not in brackets.
phraseName :: Expr Name -> Maybe Name
phraseName e = case e of
  App _ m [] | not inBrackets -> Just m
  _ -> Nothing
  where
    inBrackets = case (getAnno e).payload of
      AnnoCsn _ c : _ -> any (\ t -> t.payload == Lexer.TSymbols Lexer.TPOpen) (take 1 c.payload.tokens)
      _ -> False

-- | Where each word of a call's name after the first is written: the name
-- holds them as hidden clusters of names ('phraseOutcome'). Its other hidden
-- clusters, such as an @\@nlg@ annotation, are not words of the name.
laterWordsOf :: Name -> [SrcRange]
laterWordsOf n =
  [ r
  | AnnoCsn _ c <- (getAnno n).payload
  , not (isCsnClusterVisible c)
  , not (null c.payload.tokens)
  , all (isName . (.payload)) c.payload.tokens
  , Just r <- [c.payload.range]
  ]
  where
    isName = \ case
      Lexer.TIdentifiers _ -> True
      _ -> False

-- ----------------------------------------------------------------------------
-- Definite-incompatibility overload pre-filter (smucclaw/l4-ide#929)
-- ----------------------------------------------------------------------------
--
-- Overload resolution forks the checker per candidate BEFORE looking at the
-- arguments ('resolveTermFiltered'), and every branch — including the
-- 'ambiguousTerm' fallback — re-checks every argument subtree from scratch
-- ('matchFunTy'). With k same-name candidates the work per application node
-- is (k+1) times the work of its operands, i.e. exponential in the nesting
-- depth of overloaded-operator chains: measured base 3 for AND\/OR under
-- @IMPORT prelude@ (the boolean builtin + the prelude SET overload + the
-- fallback), which makes a flat 27-operand disjunction effectively
-- uncheckable.
--
-- The pre-filter removes candidates that DEFINITELY cannot apply, using a
-- conservative approximation of each argument's possible result-type heads.
-- Where an argument is a call itself, and the candidates of the name it calls do
-- not all give the same, the same test says which of them can apply to its own
-- arguments (legalese/l4-ide#1254): with a date or a record as a second meaning
-- of @MINUS@, @a MINUS b MINUS b@ would otherwise check @a MINUS b@ once as a
-- number and once as the record, and a chain of n doubled n times. An argument
-- that can come out as nothing at all, whatever it is checked against, such as
-- a call of a name that nothing defines, leaves no candidate: each would fail on
-- it, and the check of the fallback says why once (legalese/l4-ide#1250). "Definitely"
-- means: after peeling 'Forall' binders (mirroring 'instantiate') and
-- expanding type synonyms (mirroring 'tryExpandTypeSynonym'), the candidate
-- parameter's head constructor is rigid, every possible head of the argument
-- is rigid, and they differ — exactly the situation in which
-- 'checkExpr'\/'expect'\/'unify' must fail with a 'TypeMismatch'
-- ('unifyBase' compares rigid heads by 'Unique', and rigid heads cannot
-- change under a growing substitution). Arity mismatches and rigid
-- non-function candidates likewise cannot succeed ('matchFunTy' adds
-- 'IncorrectArgsNumberApp'\/'IllegalApp' unconditionally). EVERY uncertainty
-- — inference variables, 'Forall'-bound variables, mixfix-rewritable call
-- shapes, missing entity info, fuel exhaustion — degrades to
-- "viable"\/"unknown", never to a prune. A name with no candidate at all is not
-- an uncertainty: nothing it is an argument of can succeed.
--
-- All probes are pure reads of the environment and a pre-fork substitution
-- snapshot: no 'applySubst' (whose path compression writes the
-- substitution), no minting, no error emission. Soundness of the snapshot:
-- the substitution only ever GROWS during checking and rigid heads are
-- invariant under it, so a definite mismatch computed pre-fork remains a
-- mismatch inside every candidate branch; anything unbound at the snapshot
-- is treated as unknown.

-- | Build the candidate-viability predicate for an application with the
-- given arguments. 'const True' for nullary applications: with no arguments
-- there is nothing to be incompatible with ('matchFunTy' never fails on an
-- empty argument list).
--
-- With it comes what the check of those arguments is to know: what was worked out
-- here of the calls inside them ('CheckEnv.knownHeads'). It was worked out from an
-- earlier substitution, which can only have grown since, so it still holds; where
-- it was nothing, the one level of the call that is at hand is asked again.
appCandidateFilter :: [Expr Name] -> Check (Type' Resolved -> Bool, CheckEnv -> CheckEnv)
appCandidateFilter [] = pure (const True, id)
appCandidateFilter args = do
  env <- ask
  subst <- use #substitution
  let
    found =
      [ (a, t, (`Map.lookup` env.knownHeads) =<< callPlace a)
      | a <- args, let t = approxArgHeads env subst a ]
    heads =
      [ case before of
          Just h@(AHRigid _) -> h
          Just AHUnknown     -> nameHeads env subst a
          Nothing            -> t.whole
      | (a, t, before) <- found ]
    new = [ (a, t) | (a, t, Nothing) <- found, isJust (callPlace a) ]
    known
      | null new  = env.knownHeads
      | otherwise = foldl' (\ m (r, h) -> Map.insert r h m) env.knownHeads (foldr (uncurry inside) [] new)
  pure (candidateViable env subst heads, \ e -> e { knownHeads = known })

-- | What an expression can come out as, and what each call inside it can that the
-- pre-filter would ask about when it is checked, by where it is written.
data HeadTree = MkHeadTree
  { whole :: ArgHeads
  , parts :: [(CallPlace, ArgHeads)] -> [(CallPlace, ArgHeads)]
  }

-- | The calls inside an expression, and the expression itself if it is one.
inside :: Expr Name -> HeadTree -> [(CallPlace, ArgHeads)] -> [(CallPlace, ArgHeads)]
inside e t = case callPlace e of
  Just place -> ((place, t.whole) :) . t.parts
  Nothing    -> t.parts

-- | Where a call is written, or an operator, which is one ('callOf'), if it was
-- written at all.
callPlace :: Expr Name -> Maybe CallPlace
callPlace = \ case
  Phrase _ es           -> place Nothing es
  IfThenElse _ b e1 e2  -> place Nothing [b, e1, e2]
  e | Just (f, es) <- callOf e -> place (Just f) es
    | otherwise -> Nothing
  where
    place f es = case traverse rangeOf es of
      Just rs@(_ : _) -> Just (f, rs)
      _               -> Nothing

-- | An application, as the name and its arguments. Surface binary\/unary
-- operators desugar to applications of builtin names
-- ('desugarBinOpToFunction'), and are read as exactly that application.
-- Regulative RAnd\/ROr do not desugar this way.
callOf :: Expr Name -> Maybe (RawName, [Expr Name])
callOf = \ case
  App _ f fargs@(_ : _) -> Just (rawName f, fargs)
  And _ e1 e2           -> op andName [e1, e2]
  Or _ e1 e2            -> op orName [e1, e2]
  Implies _ e1 e2       -> op impliesName [e1, e2]
  Equals _ e1 e2        -> op equalsName [e1, e2]
  Leq _ e1 e2           -> op leqName [e1, e2]
  Geq _ e1 e2           -> op geqName [e1, e2]
  Lt _ e1 e2            -> op ltName [e1, e2]
  Gt _ e1 e2            -> op gtName [e1, e2]
  Not _ e1              -> op notName [e1]
  Plus _ e1 e2          -> op plusName [e1, e2]
  Minus _ e1 e2         -> op minusName [e1, e2]
  Times _ e1 e2         -> op timesName [e1, e2]
  DividedBy _ e1 e2     -> op divideName [e1, e2]
  Modulo _ e1 e2        -> op moduloName [e1, e2]
  Cons _ e1 e2          -> op consName [e1, e2]
  _                     -> Nothing
  where
    op nm es = Just (rawName nm, es)

-- | How one candidate parameter type can constrain matching.
data ParamHead
  = PRigid Unique
    -- ^ rigid head after synonym expansion; can rule out rigid argument heads
  | PFlex
    -- ^ anything else: never prunes

-- | The applicability shape of one candidate's declared (pre-'instantiate')
-- type.
data CandShape
  = CandFun [ParamHead]
    -- ^ a function; per-parameter constraints
  | CandShapeUnknown
    -- ^ could apply in ways we cannot bound: keep
  | CandNeverApplies
    -- ^ a rigid non-function: 'matchFunTy' must fail ('IllegalApp')

-- | The head contribution of ONE candidate binding of a name the argument
-- approximation looks up.
data HeadContrib
  = ContribNone
    -- ^ this binding can never produce a value in this position (its branch
    -- always fails), so it contributes no head
  | ContribUnknown
    -- ^ this binding's result head cannot be bounded
  | ContribHead Unique
    -- ^ this binding's result head is this rigid constructor

-- | Can this candidate be applied to arguments that come out as these? They are
-- shared across all candidate tests of a call, and not looked at when its
-- resolution does not fork.
candidateViable :: CheckEnv -> Substitution -> [ArgHeads] -> Type' Resolved -> Bool
candidateViable env subst argHs = viableCand
  where
    nargs = length argHs

    viableCand :: Type' Resolved -> Bool
    viableCand candTy =
      case candShape env subst candTy of
        CandShapeUnknown -> True
        CandNeverApplies -> False
        CandFun ps
          | length ps /= nargs -> False
          | otherwise          -> and (zipWith compatible ps argHs)

    compatible :: ParamHead -> ArgHeads -> Bool
    compatible _          (AHRigid us) | Set.null us = False
    compatible PFlex      _            = True
    compatible (PRigid _) AHUnknown    = True
    compatible (PRigid u) (AHRigid us) = u `Set.member` us

-- | Peel one leading 'Forall', mirroring what 'instantiate' does to a
-- candidate's type before 'matchFunTy' sees it. The binders become
-- wildcards: any head equal to one of them is unknowable.
peelForall :: Type' Resolved -> (Set Unique, Type' Resolved)
peelForall (Forall _ ns body) = (Set.fromList (getUnique <$> ns), body)
peelForall t                  = (Set.empty, t)

-- | Pure mirror of 'tryExpandTypeSynonym': expand a type-synonym
-- application using only the environment's entity info. Quarantined cyclic
-- synonyms are installed bodyless and therefore do not expand — same as in
-- the real checker.
pureExpandSynonym :: CheckEnv -> Resolved -> [Type' Resolved] -> Maybe (Type' Resolved)
pureExpandSynonym env r targs =
  case Map.lookup (getUnique r) env.entityInfo of
    Just (_n, KnownType _kind params (Just body)) ->
      Just (substituteType (Map.fromList (zipWith (\ pn t' -> (getUnique pn, t')) params targs)) body)
    _ -> Nothing

-- | Is this 'Unique' a rigid type-constructor head: a datatype\/builtin
-- ('KnownType' with no expansion — including quarantined cyclic synonyms,
-- which 'tryExpandTypeSynonym' also refuses to expand) or an in-scope rigid
-- type variable? Anything unknown is NOT rigid (conservative).
isRigidTyCon :: CheckEnv -> Unique -> Bool
isRigidTyCon env u =
  case Map.lookup u env.entityInfo of
    Just (_n, KnownType _ _ Nothing) -> True
    Just (_n, KnownTypeVariable)     -> True
    _                                -> False

-- | The rigid head of a type, if it provably has one, chasing the
-- substitution snapshot and expanding synonyms; 'Nothing' otherwise.
rigidHeadOf :: CheckEnv -> Substitution -> Set Unique -> Type' Resolved -> Maybe Unique
rigidHeadOf env subst wilds = goT synonymExpansionFuel
  where
    goT :: Int -> Type' Resolved -> Maybe Unique
    goT fuel t
      | fuel <= 0 = Nothing
      | otherwise =
          case t of
            InfVar _ _ i -> goT fuel =<< Map.lookup i subst
            TyApp _ r ts
              | getUnique r `Set.member` wilds -> Nothing
              | Just t' <- pureExpandSynonym env r ts -> goT (fuel - 1) t'
              | isRigidTyCon env (getUnique r) -> Just (getUnique r)
              | otherwise -> Nothing
            _ -> Nothing  -- Fun / nested Forall / Type

-- | Classify a candidate's declared type for the viability test.
candShape :: CheckEnv -> Substitution -> Type' Resolved -> CandShape
candShape env subst t0 =
  let
    (wilds, body) = peelForall t0

    goC :: Int -> Type' Resolved -> CandShape
    goC fuel t
      | fuel <= 0 = CandShapeUnknown
      | otherwise =
          case t of
            Fun _ onts _ ->
              CandFun (goP synonymExpansionFuel . optionallyNamedTypeType <$> onts)
            InfVar _ _ i ->
              maybe CandShapeUnknown (goC fuel) (Map.lookup i subst)
            TyApp _ r ts
              | getUnique r `Set.member` wilds -> CandShapeUnknown
              | Just t' <- pureExpandSynonym env r ts -> goC (fuel - 1) t'
              | isRigidTyCon env (getUnique r) -> CandNeverApplies
              | otherwise -> CandShapeUnknown
            Forall {} -> CandShapeUnknown  -- nested quantifier: be conservative
            Type {}   -> CandShapeUnknown

    goP :: Int -> Type' Resolved -> ParamHead
    goP fuel t
      | fuel <= 0 = PFlex
      | otherwise =
          case t of
            InfVar _ _ i -> maybe PFlex (goP fuel) (Map.lookup i subst)
            TyApp _ r ts
              | getUnique r `Set.member` wilds -> PFlex
              | Just t' <- pureExpandSynonym env r ts -> goP (fuel - 1) t'
              | isRigidTyCon env (getUnique r) -> PRigid (getUnique r)
              | otherwise -> PFlex
            _ -> PFlex  -- Fun / Forall / Type parameters never prune
  in
    goC synonymExpansionFuel body

-- | Approximate the possible result-type heads of an argument expression, and of
-- the calls inside it. The arguments of a call are looked at only where they can
-- tell its candidates apart ('callHeads').
approxArgHeads :: CheckEnv -> Substitution -> Expr Name -> HeadTree
approxArgHeads env subst = go
  where
    go :: Expr Name -> HeadTree
    go e = case e of
      Phrase ann es -> case phraseOutcome env ann es of
        PhraseReads r _ _  -> let t = go r in t { parts = inside r t }
        PhraseUnreadable _ -> leaf AHUnknown
      -- both branches have the type of the whole
      IfThenElse _ _ e1 e2 ->
        let t1 = go e1; t2 = go e2
        in MkHeadTree { whole = meet t1.whole t2.whole, parts = inside e1 t1 . inside e2 t2 }
      _ | Just (f, fargs) <- callOf e ->
            let ts = map (if takesNotes e then operand else go) fargs
            in MkHeadTree
              { whole = callHeads env subst f (map (.whole) ts)
              , parts = foldr (.) id (zipWith inside fargs ts) }
        | otherwise -> leaf (nameHeads env subst e)

    leaf h = MkHeadTree { whole = h, parts = id }

    -- A text written as an operand of AND or OR, directly or under a NOT or an
    -- IMPLIES there, is a note and stands for a BOOLEAN; it becomes one when the
    -- operator is checked ('setInertContext'), which an operator further in has
    -- not been.
    takesNotes = \ case
      And {}     -> True
      Or {}      -> True
      Not {}     -> True
      Implies {} -> True
      _          -> False

    operand e = case e of
      Lit _ (StringLit {}) -> leaf AHUnknown
      _                    -> go e

    meet :: ArgHeads -> ArgHeads -> ArgHeads
    meet AHUnknown h = h
    meet h AHUnknown = h
    meet (AHRigid us) (AHRigid vs) = AHRigid (Set.intersection us vs)

-- | Union the head contributions of every in-scope 'KnownTerm' candidate
-- of a name. 'resolveTerm'' selects a SUBSET of these (locals priority,
-- section proximity), so the union over all of them is a sound
-- over-approximation regardless of which subset survives. 'Nothing'
-- means unknown.
headsOfTerm :: CheckEnv -> (TermKind -> Type' Resolved -> HeadContrib) -> RawName -> Maybe (Set Unique)
headsOfTerm env contrib rn =
  go Set.empty
    [ contrib tk t
    | u <- Map.findWithDefault [] rn env.environment
    , Just (_o, KnownTerm t tk) <- [Map.lookup u env.entityInfo]
    ]
  where
    go acc []       = Just acc
    go acc (c : cs) = case c of
      ContribUnknown -> Nothing
      ContribNone    -> go acc cs
      ContribHead u  -> go (Set.insert u acc) cs

-- | The head a binding exposes when APPLIED to arguments. Arity is
-- deliberately ignored: the variadic-construction rescue can collect
-- mismatched argument counts for constructors, so any 'Fun' result head
-- must be included. A rigid non-function can never be applied
-- ('IllegalApp' is unconditional), so it contributes nothing.
appliedHead :: CheckEnv -> Substitution -> Type' Resolved -> HeadContrib
appliedHead env subst t0 = goA synonymExpansionFuel body
  where
    (wilds, body) = peelForall t0

    goA :: Int -> Type' Resolved -> HeadContrib
    goA fuel t
      | fuel <= 0 = ContribUnknown
      | otherwise =
          case t of
            Fun _ _onts rt ->
              case rigidHeadOf env subst wilds rt of
                Just u  -> ContribHead u
                Nothing -> ContribUnknown
            InfVar _ _ i ->
              maybe ContribUnknown (goA fuel) (Map.lookup i subst)
            TyApp _ r ts
              | getUnique r `Set.member` wilds -> ContribUnknown
              | Just t' <- pureExpandSynonym env r ts -> goA (fuel - 1) t'
              | isRigidTyCon env (getUnique r) -> ContribNone
              | otherwise -> ContribUnknown
            Forall {} -> ContribUnknown
            Type {}   -> ContribUnknown

-- | What a call of this name can come out as, given what its arguments can: the
-- result heads of the name's candidates. A call of a mixfix rule is a 'Phrase'
-- until it is read, and is read before this looks at it, so the name is the one
-- resolved.
--
-- Where they are one head, or none, that is the answer. Where they are several,
-- or one of them is not known, only the candidates that can apply to the
-- arguments count. A constructor can collect its arguments into a list (the
-- variadic rescue), so it counts whatever they are. A call with an argument that
-- can come out as nothing comes out as nothing.
callHeads :: CheckEnv -> Substitution -> RawName -> [ArgHeads] -> ArgHeads
callHeads env subst f argHs
  | any failsAlways argHs = AHRigid Set.empty
  | otherwise = case headsOfTerm env (const result) f of
      Just s | Set.size s <= 1 -> AHRigid s
      _ -> maybe AHUnknown AHRigid (headsOfTerm env (\ tk t -> if tk == Constructor || fits t then result t else ContribNone) f)
  where
    result = appliedHead env subst
    fits = candidateViable env subst argHs
    failsAlways = \ case
      AHRigid us -> Set.null us
      AHUnknown  -> False

-- | The heads of an expression by its own name alone, whatever its arguments are:
-- one level of environment lookups.
nameHeads :: CheckEnv -> Substitution -> Expr Name -> ArgHeads
nameHeads env subst = goE
  where
    goE :: Expr Name -> ArgHeads
    goE = \ case
      -- Direct string operands of AND\/OR have already been converted to
      -- 'Inert' by 'setInertContext' before desugaring; 'Inert' infers
      -- BOOLEAN ('inferExpr'').
      Inert {}              -> rigid1 booleanRef
      Lit _ (NumericLit {}) -> rigid1 numberRef
      Lit _ (StringLit {})  -> rigid1 stringRef
      List {}               -> rigid1 listRef
      Percent {}            -> rigid1 numberRef
      Var _ n               -> finalize (headsOfTerm env (const valueHead) (rawName n))
      App _ f []            -> finalize (headsOfTerm env (const valueHead) (rawName f))
      Phrase ann es         -> case phraseOutcome env ann es of
        PhraseReads e _ _    -> goE e
        PhraseUnreadable _   -> AHUnknown
      Proj _ base l         -> projHeads base l
      e | Just (f, _) <- callOf e -> orUnknown (headsOfTerm env (const (appliedHead env subst)) f)
        | otherwise -> AHUnknown

    rigid1 :: Resolved -> ArgHeads
    rigid1 r = AHRigid (Set.singleton (getUnique r))

    -- An empty head set means no binding of the name can succeed here, so the
    -- argument fails under every candidate alike.
    finalize :: Maybe (Set Unique) -> ArgHeads
    finalize = maybe AHUnknown AHRigid

    orUnknown :: Maybe (Set Unique) -> ArgHeads
    orUnknown = \ case
      Just us | not (Set.null us) -> AHRigid us
      _                           -> AHUnknown

    -- The head this binding exposes as a BARE occurrence (after
    -- 'instantiate' peels its quantifier).
    valueHead :: Type' Resolved -> HeadContrib
    valueHead t =
      let (wilds, body) = peelForall t
      in case rigidHeadOf env subst wilds body of
           Just u  -> ContribHead u
           Nothing -> ContribUnknown

    -- Record projection @base's l@ resolves EITHER as a qualified name
    -- (section dereference, when the base chain is a name path resolving to
    -- a term) OR as an application of the label's selector to the base
    -- ('inferExpr'' 'Proj' case). Union the possible heads of both routes;
    -- a route that cannot fire contributes nothing.
    projHeads :: Expr Name -> Name -> ArgHeads
    projHeads base l =
      let
        selM  = headsOfTerm env (const (appliedHead env subst)) (rawName l)
        qualM = case projChainRawName base l of
          Nothing  -> Just Set.empty
          Just qrn -> headsOfTerm env (const valueHead) qrn
      in
        -- with neither route, not known: a projection that reads as nothing here
        -- is left to the check to explain
        orUnknown (Set.union <$> selM <*> qualM)

    -- Mirrors @extractProjNameChain@ in 'inferExpr'': the qualified raw
    -- name a Proj chain would resolve as, if it is a pure name chain of at
    -- least two components.
    projChainRawName :: Expr Name -> Name -> Maybe RawName
    projChainRawName base l = do
      comps <- goChain base
      case comps ++ nameComponents (rawName l) of
        allComps@(_ : _ : _) ->
          Just (QualifiedName (NE.fromList (init allComps)) (last allComps))
        _ -> Nothing
      where
        goChain :: Expr Name -> Maybe [Text]
        goChain = \ case
          Var _ n1         -> Just (nameComponents (rawName n1))
          Proj _ inner fn  -> (\pre -> pre ++ nameComponents (rawName fn)) <$> goChain inner
          _                -> Nothing

        nameComponents :: RawName -> [Text]
        nameComponents = \ case
          NormalName t          -> [t]
          PreDef t              -> [t]
          QualifiedName qs fin  -> NE.toList qs ++ [fin]

-- | Emit an 'SInfo'-severity hint for each top-level CONSIDER arm whose
-- pattern is a fresh binder (matching everything) with a name suspiciously
-- close to a constructor of the scrutinee's type that no other arm covers —
-- the tell-tale shape of a misspelled constructor, which the resolver
-- silently turns into a catch-all binder ('inferPattern''s @orElse@
-- fallback). Trailing typo binders are otherwise invisible: the match is
-- exhaustive (so no missing warning) and nothing follows it (so no
-- redundancy warning), yet the program's meaning has changed.
--
-- \"Suspiciously close\" means case-insensitively equal (any length; an
-- exact-case match would have resolved as the constructor), or exactly one
-- Damerau-Levenshtein edit apart with both names at least 4 characters
-- (guards against short-name coincidences). The residual false positive —
-- a legitimate catch-all like @rest@ over a type with a constructor
-- @rent@ — is accepted because the hint never blocks: it renders at
-- 'SInfo' severity in both severity functions.
hintSuspiciousBinders :: Map Unique [Resolved] -> Type' Resolved -> [Branch Resolved] -> Check ()
hintSuspiciousBinders cl scrutTy rbranches =
  for_ rbranches \ case
    MkBranch _ (When _ (PatVar _ binder)) _ ->
      case find (suspiciouslyClose (lastNameSegment (getName binder))) uncovered of
        Just ctor -> addError (SuspiciousBinderPattern binder ctor)
        Nothing   -> pure ()
    _ -> pure ()
  where
    scrutCtors = case scrutTy of
      TyApp _ r _ -> Map.findWithDefault [] (getUnique r) cl
      _           -> []

    coveredCtorUniques = Set.fromList
      [ u
      | MkBranch _ (When _ p) _ <- rbranches
      , u <- case p of
          PatApp _ c _ -> [getUnique c]
          PatCons {}   -> [consUnique]
          _            -> []
      ]

    uncovered =
      filter (\c -> getUnique c `Set.notMember` coveredCtorUniques) scrutCtors

    suspiciouslyClose = resemblesConstructor

-- | Is a new name \"suspiciously close\" to this constructor, as
-- 'hintSuspiciousBinders' means it?
resemblesConstructor :: Text -> Resolved -> Bool
resemblesConstructor binderName ctor =
  let ctorName = lastNameSegment (getName ctor)
      lb = Text.toLower binderName
      lc = Text.toLower ctorName
  in lb == lc
     || ( min (Text.length binderName) (Text.length ctorName) >= 4
          && exactlyOneEditApart lb lc )

-- | The last segment of a name — for a qualified name (@foo.green@), the
-- part after the final dot, so a qualified typo still resembles the bare
-- constructor.
lastNameSegment :: Name -> Text
lastNameSegment n = case rawName n of
  NormalName t      -> t
  QualifiedName _ t -> t
  PreDef t          -> t

-- | Is @b@ exactly ONE Damerau-Levenshtein edit (insertion, deletion,
-- substitution, or adjacent transposition) away from @a@? Equal strings are
-- zero edits apart, i.e. 'False'. Direct comparison instead of a full
-- distance matrix: we only ever need the @== 1@ predicate.
exactlyOneEditApart :: Text -> Text -> Bool
exactlyOneEditApart a b = case compare la lb of
  EQ -> oneSubstitution || oneAdjacentTransposition
  LT -> lb - la == 1 && oneInsertion a b
  GT -> la - lb == 1 && oneInsertion b a
  where
    la = Text.length a
    lb = Text.length b

    mismatches = [ i | (i, (x, y)) <- zip [0 :: Int ..] (Text.zip a b), x /= y ]

    oneSubstitution = length mismatches == 1

    oneAdjacentTransposition = case mismatches of
      [i, j] -> j == i + 1
             && Text.index a i == Text.index b j
             && Text.index a j == Text.index b i
      _      -> False

    -- @longer@ is @shorter@ with exactly one extra character somewhere
    oneInsertion shorter longer = go (Text.unpack shorter) (Text.unpack longer) False
      where
        go [] []             skipped = skipped
        go [] [_]            _       = True
        go (x : xs) (y : ys) skipped
          | x == y    = go xs ys skipped
          | skipped   = False
          | otherwise = go (x : xs) ys True
        go _ _ _ = False

-- | What the missing-clause analysis makes of one clause of a multi-clause
-- group, from its resolved patterns. In order of severity.
data ClauseVerdict
  = ClauseCounts
    -- ^ every pattern is read ('desugarPat')
  | ClauseCoversNothing
    -- ^ the clause is left out of the analysis
  | BailGroup
    -- ^ the group is not analysed
  deriving stock (Eq, Ord, Show)

-- | A number, a piece of text, @EXACTLY@ of either, @EXACTLY@ of a value of
-- the input's type and @EXACTLY@ of the input's own name are all read
-- exactly. Any other @EXACTLY@ (@EXACTLY someConstant@,
-- @EXACTLY (someConstant PLUS 1)@) compares the input with a value the
-- analysis cannot name:
--
-- * in a column of numbers or text, the clause counts for nothing. Of the
--   infinitely many values of that column it matches one per value of the
--   other columns, and only a clause written with the input's name can cover
--   the rest of them, which also covers the one; so leaving the clause out
--   turns neither "complete" into "incomplete" nor the reverse, and no
--   suggested clause ever has to render it;
--
-- * in any other column, the group is not analysed, as before: the value is
--   one of finitely many, and reading it either way would mis-report.
--
-- "One per value of the other columns" holds only of a value that does not
-- depend on the column's own input, so an @EXACTLY@ whose expression
-- mentions that input, at any depth (@EXACTLY (n PLUS 0)@ matches every
-- @n@, @EXACTLY (n TIMES 0)@ only @0@), stands the group down instead:
-- dropping it would report a gap that is not there, and the clause pasted
-- for it would never be used. An expression that mentions only the rule's
-- OTHER inputs (@EXACTLY (m PLUS 1)@, or @EXACTLY a@ in the column after
-- @a@) still matches one value of this column per value of theirs, so it
-- counts for nothing, as a constant does.
--
-- An input declared under another name for a number, a piece of text or a
-- date (@DECLARE Age IS A NUMBER@) is one: synonyms are expanded, read off
-- the entity information with no diagnostic, before a type is classified.
-- The top-level columns are classified by their types after substitution,
-- never by the pattern's annotation; a nested position has only its
-- annotation, resolved as far as the substitution goes ('analyseMatrix'),
-- and an inference variable left there is not primitive, so it stands the
-- group down.
clauseVerdict :: EntityInfo -> Map Unique [Resolved] -> [Type' Resolved] -> [Resolved] -> [Pattern Resolved] -> ClauseVerdict
clauseVerdict ei ctorSets colTypes colScruts pats =
  maximum (ClauseCounts : zipWith3 (\ colTy scrutR -> columnVerdict ei ctorSets colTy (Just scrutR) (`sameResolved` scrutR)) colTypes colScruts pats)

-- | 'clauseVerdict' for one pattern, matched against an input of the given
-- type. The input's own name, when it has one, is read at the top as
-- matching every input; an @EXACTLY@ whose expression mentions a name for
-- which the predicate holds depends on the input, and stands the analysis
-- down.
columnVerdict :: EntityInfo -> Map Unique [Resolved] -> Type' Resolved -> Maybe Resolved -> (Resolved -> Bool) -> Pattern Resolved -> ClauseVerdict
columnVerdict ei ctorSets colTy mScrutR mentionsInput = \ case
  PatExpr _ (Var _ r) | Just scrutR <- mScrutR, r `sameResolved` scrutR -> ClauseCounts
  p -> nested (Just colTy) p
  where
    nested mty = \ case
      PatVar {}           -> ClauseCounts
      PatLit {}           -> ClauseCounts
      PatApp _ _ ps       -> maximum (ClauseCounts : map (\ p -> nested (annoType p) p) ps)
      PatCons _ p1 p2     -> max (nested (annoType p1) p1) (nested (annoType p2) p2)
      PatExpr _ (Lit {})  -> ClauseCounts
      PatExpr a (Var _ r)
        | Just (_, KnownTerm cty Constructor) <- Map.lookup (getUnique r) ei
        , Just tyUnique <- resultTypeHeadUnique cty
        , Map.member tyUnique ctorSets
        -> if isJust (view annInfo a) then ClauseCounts else BailGroup
      PatExpr _ e
        | any mentionsInput (toList e) -> BailGroup
        | Just ty <- mty, isPrimitiveType (expandSynonyms (8 :: Int) ty) -> ClauseCoversNothing
        | otherwise -> BailGroup
    annoType p = case view annInfo (getAnno p) of
      Just (TypeInfo ty _) -> Just ty
      _ -> Nothing
    expandSynonyms 0 ty = ty
    expandSynonyms k ty = case ty of
      TyApp _ r ts
        | Just (_, KnownType _ params (Just body)) <- Map.lookup (getUnique r) ei
        -> expandSynonyms (k - 1) (substituteType (Map.fromList (zipWith (\ p t -> (getUnique p, t)) params ts)) body)
      _ -> ty

-- | The missing-case analysis over guard rows that may test numbers and
-- texts, shared by the clauses of a multi-clause group ('checkClauseMatrix')
-- and a CONSIDER written by hand ('checkConsider'). The caller says how the
-- values a tier leaves uncovered render as missing rows, and how a row is
-- ranked from the ranks of its patterns ('missingPatternRanks').
--
-- Two tiers. The first analyses every row and lists every gap exactly: a
-- number or a piece of text is one value of its position, and a position of
-- them has no end of other values, so only a row that leaves the position
-- open covers the rest, and the gap that remains renders as open there
-- ('expandToPatterns'). When that list is longer than the cap, or the
-- nablas outgrow theirs, the second tier re-analyses the rows WITHOUT a
-- number or text (Maranget's own witness for a position whose values cannot
-- all be named): its rows are not an exact partition, but each is needed and
-- pasting them completes the match. Rows of literals alone leave no row to
-- analyse, and then everything is uncovered: one row, every position open.
-- So a position of literals with no catch-all always warns. Rows with no
-- number or text in them have only the first tier.
--
-- When a row was left out ('ClauseCoversNothing'), only the second tier is
-- reported. The first could list a keyed gap that the row left out covers:
-- with @f 2 "b"@, @f (EXACTLY two) s@ and @f 1 s@ it would list @2 s@, and
-- every @(2, s)@ meets the second clause. The second tier leaves every number
-- and text position open, and each of its rows holds a value that no row
-- matches: a left-out row matches one value of its position for each value
-- of the others, so putting there a value that no row names and no left-out
-- row matches gives one.
--
-- Returns the missing rows when a tier's list fits, ordered, with the
-- redundant branches (fail-open otherwise, the same contract as
-- 'analyzeGuardRows': no warning is better than a wrong one or a hang);
-- and the redundant branches of whichever analysis ran, for when no list
-- fits. The redundant branches come from the exact analysis when it ran,
-- which sees every row; a branch the coarse analysis finds redundant is
-- covered by a subset of the rows above it, so that verdict holds too.
--
-- Rows with no number or text in them, and none left out, have no second
-- tier to fall back to, and a list over the cap would leave them silent. (An
-- @EXACTLY@ of a number or a piece of text is a row left out: it counts for
-- nothing there.) The caller may allow them a longer list instead
-- ('maxOverflowSuggestions'): the first rows of the exact list, each a gap
-- that is really there, so that the warning is partial and not absent; the
-- verdict's 'Bool' says that more rows were missing than are listed. The rows
-- are taken from the lazy list the first tier renders, so the cost is that of
-- the rows listed and not of the rows missing: a gap of millions of rows costs
-- the same as one of 129. A clause group allows none, and stays silent past the
-- cap.
literalTiers
  :: ListCaps
  -> Map Unique [Resolved]
  -- ^ the constructor sets ('constructorsInScopeFromEntityInfo')
  -> Bool
  -- ^ whether a row was left out
  -> Maybe Int
  -- ^ how many rows to list, at most, when the first tier's list is over the
  -- cap and there is no second tier ('Nothing': none, and no warning)
  -> ([Nabla Resolved] -> [r])
  -- ^ the missing rows one tier's uncovered values render as
  -> ((Pattern Resolved -> [Int]) -> r -> [Int])
  -- ^ a missing row's rank, from its patterns' ranks
  -> [([Guard Info Resolved], Branch Resolved)]
  -> (Maybe ([r], Bool, [Branch Resolved]), [Branch Resolved])
literalTiers caps ctorSets leftOut overflow render rankRow rows = (verdict, redundantAnyway)
  where
    -- 'Nothing' when the cap on uncovered sets trips.
    analyse = \ case
      -- No row matches anything: nothing is covered. (Zero rows must not
      -- reach 'foldr1'.)
      [] -> Just ([Consistent Set.empty], [])
      rs ->
        let tree = foldr1 PatOr [ foldr PatAnd (PatLeaf b) gs | (gs, b) <- rs ]
        in flattenPatTree (concretizeInfo ctorSets tree) >>= analyzeGuardRows caps.uncoveredSets
    exact = analyse rows
    -- Only rows with a number or a piece of text in them, or with a row
    -- left out, have a second tier: for any other, it would re-run the same
    -- rows.
    hasSecondTier = leftOut || any (any isLitGuard . fst) rows
    coarse = do
      guard hasSecondTier
      analyse (filter (not . any isLitGuard . fst) rows)
    ranked = List.sortOn (rankRow (missingPatternRanks ctorSets keyOrder))
    fit (uncovered, redundant) =
      let missingRows = render uncovered
          overCap = length (take (most + 1) missingRows) > most
      in if overCap then Nothing else Just (ranked missingRows, False, redundant)
    -- A list that is cut and says so may be cut below the usual number, which
    -- it is where @--max-memory@ asks for less; one that is withheld may not.
    most
      | hasSecondTier = caps.missingListed
      | otherwise = maybe id min overflow caps.missingListed
    keyOrder = nubOrd [ k | (gs, _) <- rows, LitGuard _ k <- gs ]
    verdict = case guard (not leftOut) *> exact >>= fit of
      Just v -> Just v
      Nothing
        | hasSecondTier -> do
            (missingRows, more, redundant2) <- coarse >>= fit
            pure (missingRows, more, maybe redundant2 snd exact)
        -- The first tier's list is all there is. Past the cap it is cut, not
        -- withheld; if the nablas outgrew theirs there is no list at all.
        | otherwise -> do
            limit <- overflow
            (uncovered, redundant) <- exact
            let found = take (limit + 1) (render uncovered)
            pure (ranked (take limit found), length found > limit, redundant)
    -- When neither tier's list fits, the missing warning is withheld, and
    -- the branches never used are still reported, from whichever analysis
    -- ran (the exact one when it did).
    redundantAnyway = maybe [] snd (exact <|> coarse)

-- | A missing pattern's rank, for listing missing rows in the order main's
-- analysis lists them: through the pattern in the order it is written, a
-- constructor by its place in its type's declaration, a number or a piece of
-- text by the order in which the rows first name it (the keys, in that
-- order), and an open position after both (@1 Gold@, @2 Gold@, @level Gold@).
-- That is also an order the rows can be pasted in: where two rows first
-- differ, the upper one names a constructor, a number or a text, which the
-- lower one names differently or leaves open, so no row is covered by a row
-- above it.
missingPatternRanks :: Map Unique [Resolved] -> [LitKey] -> Pattern Resolved -> [Int]
missingPatternRanks ctorSets keyOrder = ranks
  where
    ranks = \ case
      PatApp _ c ps   -> ctorRank (getUnique c) : concatMap ranks ps
      PatCons _ h t   -> ctorRank consUnique : ranks h <> ranks t
      PatLit _ l      -> [keyRank (litKey l)]
      PatVar {}       -> [maxBound]
      PatExpr {}      -> [maxBound]
    ctorRank u = Map.findWithDefault 0 u ctorIndex
    -- A constructor's place in its type: the order the constructor sets list
    -- them, which is the order they were declared in, and TRUE before FALSE,
    -- as main lists them.
    ctorIndex =
      Map.fromList $
        [ (getUnique c, i) | cs <- Map.elems ctorSets, (i, c) <- zip [0 :: Int ..] cs ]
          <> [(trueUnique, 0), (falseUnique, 1)]
    keyRank k = fromMaybe (length keyOrder) (List.elemIndex k keyOrder)

-- | The first spelling the patterns give each number or piece of text, with
-- its tokens, so that a suggested key prints as written ('literalAsWritten'):
-- @1.50@ as @1.50@, not @1.5@.
literalSpellings :: [Pattern Resolved] -> Map LitKey Lit
literalSpellings pats =
  Map.fromListWith (\ _ firstSpelling -> firstSpelling)
    [ (litKey l, l) | l <- concatMap patLits pats ]
  where
    patLits = \ case
      PatLit _ l          -> [l]
      PatExpr _ (Lit _ l) -> [l]
      PatApp _ _ ps       -> concatMap patLits ps
      PatCons _ p1 p2     -> patLits p1 <> patLits p2
      PatVar {}           -> []
      PatExpr {}          -> []

-- | A suggested pattern with each key in its first spelling
-- ('literalSpellings').
respellLiterals :: Map LitKey Lit -> Pattern Resolved -> Pattern Resolved
respellLiterals spellings = respell
  where
    respell = \ case
      PatLit a l      -> PatLit a (Map.findWithDefault l (litKey l) spellings)
      PatApp a c ps   -> PatApp a c (map respell ps)
      PatCons a p1 p2 -> PatCons a (respell p1) (respell p2)
      p               -> p

-- | A guard that pins the scrutinee to a number or a piece of text.
isLitGuard :: Guard i n -> Bool
isLitGuard = \ case
  LitGuard {} -> True
  MkGuard {}  -> False

inferExpr :: Expr Name -> Check (Expr Resolved, Type' Resolved)
inferExpr = inferExprGiven Nothing

-- | 'inferExpr' for an expression that the caller checks against a type, which
-- it gives here before the expression is read, when it has it. Only a rule and
-- a @BRANCH@ read it ('inferRegulative', 'givenContractType'); an @RAND@ and an
-- @ROR@ unify the type with their own before their operands are read
-- ('checkRegulativeBinOp'), and any other expression is inferred, and the
-- caller's check of the type that comes back is what reports one that does not
-- fit.
inferExprGiven :: Maybe (Type' Resolved) -> Expr Name -> Check (Expr Resolved, Type' Resolved)
inferExprGiven expected g = softprune $ errorContext (WhileCheckingExpression g) do
  (re, te) <- inferExpr' expected g
  re' <- setAnnResolvedType te Nothing re
  pure (re', te)

inferExpr' :: Maybe (Type' Resolved) -> Expr Name -> Check (Expr Resolved, Type' Resolved)
inferExpr' expected g =
  case g of
    And ann e1 e2 -> do
      -- Set inert context to AND for subexpressions before desugaring
      let e1' = setInertContext InertCtxAnd e1
          e2' = setInertContext InertCtxAnd e2
      dsFun <- desugarBinOpToFunction (rawName andName) (And ann e1' e2') ann e1' e2'
      -- @l UNLESS r@ is parsed as @l AND (NOT r)@ ('L4.Parser.infixUnless'),
      -- and that NOT has no keyword of its own: tell it which operand is @r@.
      let withUnlessOperand = case e2 of
            Not _ r | operatorAsWritten ann == Just "UNLESS" -> local (set #unlessOperand (rangeOf r))
            _ -> id
      withUnlessOperand $ inferOperatorApp (binaryOperands ann) dsFun
    Or ann e1 e2 -> do
      -- Set inert context to OR for subexpressions before desugaring
      let e1' = setInertContext InertCtxOr e1
          e2' = setInertContext InertCtxOr e2
      dsFun <- desugarBinOpToFunction (rawName orName) (Or ann e1' e2') ann e1' e2'
      inferOperatorApp (binaryOperands ann) dsFun
    RAnd ann e1 e2 -> do
      -- nothing says the compound's type: a fresh DEONTIC, which the LEFT
      -- operand then fixes for the right (see 'checkRegulativeBinOp')
      partyT <- fresh (NormalName "party")
      actT <- fresh (NormalName "action")
      regulativeBinOpAt (contract partyT actT) "RAND" RAnd InertCtxAnd ann e1 e2
    ROr ann e1 e2 -> do
      partyT <- fresh (NormalName "party")
      actT <- fresh (NormalName "action")
      regulativeBinOpAt (contract partyT actT) "ROR" ROr InertCtxOr ann e1 e2
    Implies ann e1 e2 -> do
      dsFun <- desugarBinOpToFunction (rawName impliesName) g ann e1 e2
      inferOperatorApp (binaryOperands ann) dsFun
    Equals ann e1 e2 -> do
      dsFun <- desugarBinOpToFunction (rawName equalsName) g ann e1 e2
      inferOperatorApp (binaryOperands ann) dsFun
    Leq ann e1 e2 -> do
      dsFun <- desugarBinOpToFunction (rawName leqName) g ann e1 e2
      inferOperatorApp (binaryOperands ann) dsFun
    Geq ann e1 e2 -> do
      dsFun <- desugarBinOpToFunction (rawName geqName) g ann e1 e2
      inferOperatorApp (binaryOperands ann) dsFun
    Lt ann e1 e2 -> do
      dsFun <- desugarBinOpToFunction (rawName ltName) g ann e1 e2
      inferOperatorApp (binaryOperands ann) dsFun
    Gt ann e1 e2 -> do
      dsFun <- desugarBinOpToFunction (rawName gtName) g ann e1 e2
      inferOperatorApp (binaryOperands ann) dsFun
    Not ann e -> do
      dsFun <- desugarUnaryOpToFunction (rawName notName) g ann e
      -- The NOT of @l UNLESS r@ (see the 'And' case) names @r@ as the second
      -- operand of UNLESS.
      unlessOperand <- asks (.unlessOperand)
      let operand
            | isJust unlessOperand, rangeOf e == unlessOperand =
                Just (const (ExpectOperatorArgContext "UNLESS" (Just 2)))
            | otherwise = prefixOperand ann
      inferOperatorApp operand dsFun
    Plus ann e1 e2 -> do
      dsFun <- desugarBinOpToFunction (rawName plusName) g ann e1 e2
      inferOperatorApp (binaryOperands ann) dsFun
    Minus ann e1 e2 -> do
      dsFun <- desugarBinOpToFunction (rawName minusName) g ann e1 e2
      inferOperatorApp (binaryOperands ann) dsFun
    Times ann e1 e2 -> do
      dsFun <- desugarBinOpToFunction (rawName timesName) g ann e1 e2
      inferOperatorApp (binaryOperands ann) dsFun
    DividedBy ann e1 e2 -> do
      dsFun <- desugarBinOpToFunction (rawName divideName) g ann e1 e2
      inferOperatorApp (binaryOperands ann) dsFun
    Modulo ann e1 e2 -> do
      dsFun <- desugarBinOpToFunction (rawName moduloName) g ann e1 e2
      inferOperatorApp (binaryOperands ann) dsFun
    Cons ann e1 e2 -> do
      dsFun <- desugarBinOpToFunction (rawName consName) g ann e1 e2
      inferOperatorApp (binaryOperands ann) dsFun
    Proj ann e l -> do
      -- Try to resolve as a qualified name (for section dereferencing), but only
      -- if the base is not a local binding. This ensures `r's f` prefers record
      -- field access when `r` is a local variable, even if a global `r.f` exists.
      baseIsLocal <- isBaseLocalBinding (Proj ann e l)
      if baseIsLocal
        then inferRecordProjection ann e l  -- Base is local, prefer record projection
        else do
          let maybeQualifiedName = extractProjNameChain (Proj ann e l)
          case maybeQualifiedName of
            Just qualifiedRawName@(QualifiedName _ _) -> do
              options <- lookupRawNameInEnvironment qualifiedRawName
              -- Filter to only term entities. If the qualified name exists only as a
              -- section/type (not a term), we should fall back to record projection.
              -- See PR #759 review comment for details.
              let termOptions = filter isTermEntity options
              case termOptions of
                [] -> inferRecordProjection ann e l  -- No term match, fall back to record projection
                _  -> do
                  -- Found as qualified name with a term binding, resolve it
                  -- Mirror the Var case: resolve then instantiate to freshen polymorphic types
                  let qualifiedName = MkName (l ^. annoOf) qualifiedRawName
                  (resolved, pt) <- resolveTerm qualifiedName
                  t <- instantiate pt
                  pure (Var ann resolved, t)
            _ -> inferRecordProjection ann e l  -- Not a valid chain, use record projection
      where
        -- Check if the base (innermost) expression in a Proj chain is a local binding.
        -- This is used to prefer record projection over qualified name resolution when
        -- the base is a local variable (lambda parameter, pattern binding, etc.).
        isBaseLocalBinding :: Expr Name -> Check Bool
        isBaseLocalBinding expr = case getBaseVar expr of
          Nothing -> pure False
          Just baseName -> do
            options <- lookupRawNameInEnvironment (rawName baseName)
            pure $ any isLocalTerm options
          where
            -- Extract the innermost Var from a Proj chain
            getBaseVar :: Expr Name -> Maybe Name
            getBaseVar (Var _ n) = Just n
            getBaseVar (Proj _ inner _) = getBaseVar inner
            getBaseVar _ = Nothing

            -- Check if a CheckEntity is a Local term
            isLocalTerm :: (Unique, Name, CheckEntity) -> Bool
            isLocalTerm (_, _, KnownTerm _ Local) = True
            isLocalTerm _ = False

        -- Helper to extract a chain of names from a Proj expression and convert to QualifiedName
        -- For `a's b's c`, we want to produce QualifiedName ("a" :| ["b"]) "c"
        -- Returns Just (QualifiedName qualifiers finalName) if successful
        extractProjNameChain :: Expr Name -> Maybe RawName
        extractProjNameChain expr = do
          chain <- go expr  -- Returns names in order: [a, b, c]
          case chain of
            (hd : rest@(_ : _)) ->
              -- At least 2 elements: qualifiers are all but last, final is the last
              let (qualifiers, final) = (NE.fromList (init (hd : rest)), last (hd : rest))
              in Just $ QualifiedName qualifiers final
            _ -> Nothing  -- Need at least 2 elements for a qualified name
          where
            -- Extract names in order from innermost to outermost
            -- Preserves structure of already-qualified names (e.g., `Section Alpha`.`Subsection Beta`'s x
            -- becomes ["Section Alpha", "Subsection Beta", "x"] not ["Section Alpha.Subsection Beta", "x"])
            go :: Expr Name -> Maybe [Text]
            go (Var _ n) = Just (rawNameToComponents (rawName n))
            go (Proj _ inner fieldName) = do
              innerNames <- go inner
              pure $ innerNames ++ rawNameToComponents (rawName fieldName)
            go _ = Nothing

            -- Convert a RawName to its component parts, preserving QualifiedName structure
            rawNameToComponents :: RawName -> [Text]
            rawNameToComponents (NormalName t) = [t]
            rawNameToComponents (PreDef t) = [t]
            rawNameToComponents (QualifiedName qs final) = NE.toList qs ++ [final]

        -- Original record projection logic
        inferRecordProjection :: Anno -> Expr Name -> Name -> Check (Expr Resolved, Type' Resolved)
        inferRecordProjection projAnn projE projL = do
          -- Handling this similar to App.
          --
          -- 1. The label resolves under 'LocalsSpareSelectors': an in-scope
          -- local of the same name does not get to shadow the field's selector
          -- here (smucclaw/l4-ide#930). Everywhere else locals still win
          -- absolutely — see 'resolveProjectionLabel'.
          (rl, pt) <- resolveProjectionLabel projL
          t <- instantiate pt

          -- 2. - 5.
          (res, rt) <- matchFunTy (ExpectAppArgContext True rl) rl t [projE]

          re <-
            case res of
              [re'] -> pure re'
              -- Unreachable invariant: we pass the singleton [projE] above, and
              -- every 'matchFunTy' branch returns exactly one resolved expr per
              -- argument (zip3 traversals; error branches 'traverse inferExpr args';
              -- Check nondeterminism forks whole computations, never concatenates
              -- result lists), so the singleton match always succeeds (see
              -- specs/as-built/tc-soundness.md).
              -- Fail strictly at the site rather than 'pure $ error ...', which
              -- would plant a lazy bottom inside the returned 'Proj' node that
              -- detonates arbitrarily far away (eval/nlg/serialization).
              _ -> error "internal error in matchFunTy: projection expected exactly one resolved argument"

          checkOpenedRead projL re
          pure (Proj projAnn re rl, rt)
    Var ann n -> do
      (r, pt) <- resolveTerm n
      t <- instantiate pt
      pure (Var ann r, t)
    Lam ann givens e -> do
      (rgivens', rargts, extends) <- inferLamGivens givens
      (re, te, rgivens) <- extendKnownMany extends $ do
        (re, te) <- inferExpr e
        -- We have to resolve NLG annotations now, as the 'Lam' brings new
        -- variables into scope.
        rgivens <-
          -- See Note [Adding type information to all binders]
          traverse resolvedType rgivens'
            >>= nlgGivenSig
        nlgRe <- nlgExpr re
        pure (nlgRe, te, rgivens)
      pure (Lam ann rgivens re, fun_ rargts te)
    -- The arguments of an application are VALUES ('asValue'): a deonton
    -- among them is handed to the function, which may attach it anywhere.
    -- The function itself is a name, so the whole node is checked that way.
    App ann n es -> inferApp Nothing ann n es
    -- A phrase is checked as what it reads as in scope ('phraseOutcome'): the
    -- calls it makes, which are applications. One that reads no way, or more
    -- than one, is reported, and nothing in it is checked.
    Phrase ann es -> do
      env <- ask
      case phraseOutcome env ann es of
        PhraseReads e opened percents -> do
          unless (null opened) $
            modifying' #openedPhraseReads (Set.union (Set.fromList opened))
          traverse_ (addWarning . PercentReachChanged) percents
          inferExpr' expected e
        PhraseUnreadable err -> do
          addError err
          t <- fresh (NormalName "phrase")
          pure (Phrase ann [], t)
    AppNamed ann n nes _morder -> asValue do
      -- Whether the callee is an overload is a fact about THIS site: it is read
      -- straight after the name resolves, from a mark cleared just before, so
      -- that a choice made at an earlier site cannot reach this one (review
      -- silent N3: the mark used to persist, and a later, unambiguous site of
      -- the chosen rule then lost its default). 'resolveTermFilteredIn' sets it,
      -- with the types of the candidates the callee was chosen over; which of
      -- them are rivals depends on the inputs this site names.
      binderSupplies <- traverse (\ (MkNamedExpr _ nm _) -> isSectionBinderSupply nm) nes
      assign #overloadedCallees Map.empty
      -- @x WITH …@ heads an application too (#1567), unless every name written
      -- is a section input, which a value takes as well.
      shadowing <-
        if null nes || and binderSupplies then pure LocalsShadowAll else appliedHeadShadowing
      (rn, pt) <- resolveTermFilteredIn shadowing (const True) (const True) n pure
      rivals <- Map.findWithDefault [] (getUnique rn) <$> use #overloadedCallees
      let binderOnly = not (null nes) && and binderSupplies
          nameRivals = filter (couldTakeNamedSite binderOnly) rivals
      t <- instantiate pt
      -- A named application with nothing written after the keyword is @T
      -- WITHAL@: the parser reads @WITH@ with one or more arguments, so this
      -- is the only way a parsed one comes out empty ('inferWithal'). It takes
      -- the name-level overload test, not 'siteTakesNoDefault': it writes no
      -- value for a rival to fit or not fit, so any rival that could take a
      -- named site by its name is reason enough to refuse.
      (ornes, rt) <-
        if null nes
          then do
            -- The error for the spelling, one for each @T WITHAL@; a name that
            -- is not in scope has its own error and no more to say.
            case rn of
              OutOfScope {} -> pure ()
              _             -> addError $ WithalRemoved MkWithalRemovedInfo { range = rangeOf ann, name = n }
            inferWithal (not (null nameRivals)) rn t
          else do
            -- An input written twice is refused, and only its first writing is
            -- checked and kept ('splitRepeatedNamedInputs').
            nes' <- refuseRepeatedNamedInputs rn nes
            noDefault <- siteTakesNoDefault rn t nes' nameRivals
            inferAppNamed noDefault rn t nes'
      let (order, rnes) = unzip ornes
      pure (AppNamed ann rn rnes (Just order), rt)
    -- Record update (RECORD-UPDATE-SPEC R3). The node survives into
    -- 'CheckResult.program' (R3.1); the evaluator and the translators expand it
    -- themselves ("L4.Elaborate"). The checker's part is to refuse what cannot
    -- be expanded, and to record on the node which record is being rebuilt.
    --
    -- Head resolution needs no filter of its own, which is worth stating
    -- because R3.2 expected one. The head is inferred as an ORDINARY
    -- expression, so a name bound both as a record value and as a
    -- named-argument function (R3.2's two-@acme@ witness) forks the usual way;
    -- the function-typed candidate then fails here with 'UpdateHeadNotRecord',
    -- an SError, and 'L4.TypeCheck.Types.viableCandidate' drops it. The
    -- type-directed disambiguation R3.2 asked for is what the existing
    -- machinery already does once a non-record head is a hard error.
    Update ann base nes _ -> asValue do
      (rbase, tbase) <- inferExpr base
      tbase' <- applySubst tbase
      updateBaseRecord tbase' >>= \ case
        Left err -> do
          addError err
          -- Still infer the field VALUES, so mistakes inside them are reported
          -- on this pass rather than only after the head is fixed. Their names
          -- cannot be resolved — that needs the field list we just failed to
          -- find — so, as in 'inferAppNamed', the node keeps no arguments.
          traverse_ (\ (MkNamedExpr _ _ e) -> void (inferExpr e)) nes
          v <- fresh (NormalName "update")
          pure (Update ann rbase [] Nothing, v)
        Right (ctor, onts) -> do
          -- Obligation 2 of R3.1, first of three: construction gets the
          -- duplicate-field rejection for free from 'supplyAppNamed' consuming
          -- the parameter list as it matches, and reports the second mention as
          -- out of scope. On a partial list that reading would be actively
          -- misleading, so say what it is.
          for_ (duplicateNames [n | MkNamedExpr _ n _ <- nes]) (addError . DuplicateUpdateField)
          rnes <- supplyUpdateFields ctor (zip [0 ..] onts) nes
          let named r = (getUnique r, rawName (getOriginal r))
              target = MkUpdateTarget (named ctor) <$>
                traverse (\ (MkOptionallyNamedType _ mn _) -> named <$> mn) onts
          pure (Update ann rbase rnes target, tbase')
    IfThenElse ann e1 e2 e3 -> do
      v <- fresh (NormalName "ifthenelse")
      re <- checkIfThenElse ExpectIfBranchesContext ann e1 e2 e3 v
      pure (re, v)
    MultiWayIf ann es e -> do
      v <- fresh (NormalName "multiwayif")
      givenContractType expected v
      re <- checkMultiWayIf ann es e v
      pure (re, v)
    Regulative ann deonton -> inferRegulative expected ann deonton
    Ended ann ends part next -> inferEnded expected ann ends part next
    Consider ann e branches -> do
      v <- fresh (NormalName "consider")
      re <- checkConsider ExpectConsiderBranchesContext ann e branches v
      pure (re, v)
--    ParenExpr ann e -> do
--      (e', t) <- inferExpr e
--      pure (ParenExpr ann e', t)
    Lit ann l -> do
      t <- inferLit l
      pure (Lit ann l, t)
    List ann es -> do
      warnListHoldsOnlyBullets ann es
      v <- fresh (NormalName "list")
      res <- traverse (\ e -> checkExpr ExpectHomogeneousListContext e v) es
      pure (List ann res, list v)
    Where ann e ds -> do
      let
        preScanDecl = mapMaybeM scanTyDeclLocalDecl
        scanDecl = mapMaybeM inferTyDeclLocalDecl
        scanFuns = mapMaybeM scanFunSigLocalDecl

      (rds, extends, mixfixAdds) <- withScanTypeAndSigEnvironment preScanDecl scanDecl scanFuns ds \rdecides -> do
        (rds, extends) <- unzip <$> traverse inferLocalDecl ds
        pure (rds, extends, buildMixfixRegistry rdecides)
      (re, t) <- withExtraMixfix mixfixAdds $
        extendKnownMany (dedupCheckInfos (concat extends)) $ inferExpr e
      pure (Where ann re rds, t)
    LetIn ann ds e -> do
      refuseLetOverFileName ds
      let
        preScanDecl = mapMaybeM scanTyDeclLocalDecl
        scanDecl = mapMaybeM inferTyDeclLocalDecl
        scanFuns = mapMaybeM scanFunSigLocalDecl

      (rds, extends, mixfixAdds) <- withScanTypeAndSigEnvironment preScanDecl scanDecl scanFuns ds \rdecides -> do
        (rds, extends) <- unzip <$> traverse inferLocalDecl ds
        pure (rds, extends, buildMixfixRegistry rdecides)
      (re, t) <- withExtraMixfix mixfixAdds $
        extendKnownMany (dedupCheckInfos (concat extends)) $ inferExpr e
      pure (LetIn ann rds re, t)
    Event ann ev -> do
      (ev', ty) <- inferEvent ev
      pure (Event ann ev', ty)
    Percent ann e -> do
      e' <- checkExpr ExpectPercentArgumentContext e number
      pure (Percent ann e', number)
    Fetch ann e -> do
      dsFun <- desugarUnaryOpToFunction (rawName fetchName) g ann e
      inferOperatorApp (prefixOperand ann) dsFun
    Env ann e -> do
      dsFun <- desugarUnaryOpToFunction (rawName envName) g ann e
      inferOperatorApp (prefixOperand ann) dsFun
    Post ann e1 e2 e3 -> do
      e1' <- checkExpr ExpectPostUrlContext e1 string
      e2' <- checkExpr ExpectPostHeadersContext e2 string
      e3' <- checkExpr ExpectPostBodyContext e3 string
      pure (Post ann e1' e2' e3', string)
    Record ann mParty cell val isOfficial mHence -> do
      -- STATE-AS-LEDGER M1: the cell is a string-keyed path; the value may be of
      -- any type. Without a HENCE (M1, expression position) the whole
      -- RECORD/COMMIT/ATTEST expression has the *value's* type.
      --
      -- STATE-AS-LEDGER M5: with a HENCE continuation @k@, the write is an
      -- event-free deontic *step*, so the expression has the *type of @k@* (a
      -- @CONTRACT …@ / DEONTIC type), not the value's type. The value's type is
      -- recorded only (it is told to the ledger, not returned). Making the type
      -- deontic gives a SOFT placement restriction (redteam #1): a @RECORD…HENCE@
      -- only type-checks where a deontic VALUE is expected. That includes the
      -- HENCE/LEST followup position we care about, but is broader than it (any
      -- deontic-typed context would also accept it); it will NOT type-check in an
      -- expression position wanting the value's type, which rules out the obvious
      -- misuse. A HARD followup-ONLY restriction (closing the effect-on-force
      -- timing worry completely) would need a separate well-formedness pass and is
      -- deferred — see STATE-AS-LEDGER-SPEC Appendix B.5(1).
      cell' <- checkExpr ExpectRecordCellContext cell string
      -- ADVISE: an optional recipient qualifier is typechecked EXACTLY as a
      -- cross-party RECALL's party is (a fresh party type,
      -- 'ExpectRegulativePartyContext'), so an ADVISE recipient and a RECALL party
      -- are the same kind of value. The recipient does not change the result type.
      mParty' <- traverse (\p -> do
                   partyT <- fresh (NormalName "party")
                   checkExpr ExpectRegulativePartyContext p partyT) mParty
      (val', valT) <- inferExpr val
      case mHence of
        Nothing -> pure (Record ann mParty' cell' val' isOfficial Nothing, valT)
        Just hence -> do
          (hence', henceT) <- inferExpr hence
          pure (Record ann mParty' cell' val' isOfficial (Just hence'), henceT)
    ReadCell ann mParty isOfficial mode cell -> do
      -- STATE-AS-LEDGER M1.5 / M4.5: the cell is a string-keyed path; the read is
      -- polymorphic in the stored value (the flat ledger is untyped at runtime),
      -- so @RECALL [<party>'s | OFFICIAL's] <cell>@ has type @MAYBE a@ for a fresh
      -- @a@ pinned by the use site — exactly what M3's
      -- @fromMaybe <presumption> (RECALL cell)@ consumes.
      --
      -- Approach B ('RecallAll', @RECALL ALL …@): the collect-all read folds
      -- EVERY assignment to the cell, so its result type is @LIST OF a@ instead
      -- of @MAYBE a@ (same fresh @a@). The result type is otherwise the same
      -- regardless of which ledger (own/party/official) is read.
      --
      -- M4.5: an optional party qualifier is typechecked EXACTLY as a PARTY
      -- clause's party is (a fresh party type, 'ExpectRegulativePartyContext'),
      -- mirroring 'checkDeonton'/'inferEvent'. The OFFICIAL read has no party.
      cell' <- checkExpr ExpectRecordCellContext cell string
      mParty' <- traverse (\p -> do
                   partyT <- fresh (NormalName "party")
                   checkExpr ExpectRegulativePartyContext p partyT) mParty
      a <- fresh (NormalName "cell")
      let resultT = case mode of
            RecallLast -> maybeType a
            RecallAll  -> list a
      pure (ReadCell ann mParty' isOfficial mode cell', resultT)
    ReadNorm ann word phrase mParty modal con wild branch asOf -> do
      -- NORM-LOG-SPEC N4b (built by Claude 2026-11-24, pending Meng's review):
      -- a BOOLEAN, true when a norm the pattern matches is in the state the
      -- phrase names. Where it may stand is refused here, because there it has
      -- no answer ('ReadRefusal'). A party is checked as a PARTY clause's is.
      guarded <- asks (.inGuard)
      let refuse r = addError (ReadNormRefused r g)
      when (not guarded && isNothing asOf) (refuse ReadNoInstant)
      -- a word that cannot fit this kind of rule would answer "no" for every trace
      when (not (readWordFits word modal)) (refuse (ReadWordNotForModal word modal))
      mParty' <- traverse (\ p -> do
                   partyT <- fresh (NormalName "party")
                   checkExpr ExpectRegulativePartyContext p partyT) mParty
      asOf' <- traverse (\ t -> checkExpr ExpectRegulativeTimestampContext t number) asOf
      (con', conT) <- resolveConstructor con
      let fields = case conT of
            Fun _ args _ -> length args
            _            -> 0
      when (fields /= wild) (refuse (ReadArity (rawName con) fields wild))
      -- the marker: resolved to the unique no definition has, so that the
      -- module's reads are found from its names ('moduleReadsNormLog')
      pure (ReadNorm ann word (Ref phrase normLogReadUnique phrase) mParty' modal con' wild branch asOf', boolean)
    Concat ann es -> do
      res <- traverse (\ e -> checkExpr ExpectConcatArgumentContext e string) es
      pure (Concat ann res, string)
    AsString ann e -> do
      -- AsString can accept any primitive type and convert it to string
      (re, te) <- inferExpr e
      unless (isStringCoercible te) $
        addError (TypeMismatch ExpectAsStringArgumentContext string te)
      pure (AsString ann re, string)
    Breach ann mParty mReason -> do
      -- Breach is a terminal clause that represents a contract breach
      partyT <- fresh (NormalName "party")
      actionT <- fresh (NormalName "action")
      mParty' <- traverse (checkBreachParty partyT) mParty
      mReason' <- traverse (\r -> checkExpr ExpectBreachReasonContext r string) mReason
      pure (Breach ann mParty' mReason', contract partyT actionT)
    Refuse ann msg -> do
      -- REFUSE is an expression AT ANY TYPE. That is not a special typing rule:
      -- 'checkExpr' falls through to infer-then-'expect'
      -- (see the catch-all of 'checkExpr' below), and a fresh inference
      -- variable unifies with whatever type the context expects. So a refusal
      -- can sit in an OTHERWISE arm of a NUMBER-valued decision and equally in
      -- one at a user-declared record type.
      --
      -- ('Breach' is NOT the model for this: it returns a concrete
      -- @CONTRACT party action@ built from two fresh variables.)
      rmsg <- checkExpr ExpectRefuseMessageContext msg string
      t <- fresh (NormalName "refused")
      pure (Refuse ann rmsg, t)
    Inert ann txt ctx -> do
      -- Inert elements are grammatical scaffolding with context-aware evaluation
      -- In AND context: True (identity), in OR context: False (identity)
      pure (Inert ann txt ctx, boolean)
    -- A lifecycle position as a value (§2.6 card B1): an instant on the
    -- trace's clock, so a NUMBER (an INSTANT once T1's sort exists).
    Lifecycle ann p -> do
      checkLifecycle p g
      pure (Lifecycle ann p, number)

isStringCoercible :: Type' Resolved -> Bool
isStringCoercible ty = case ty of
  InfVar{} -> True
  TyApp _ tyRef [] ->
    let t = nameToText (getName tyRef)
    in t `elem` ["NUMBER", "STRING", "BOOLEAN", "DATE"]
  _ -> False

-- | Check if a type is a primitive type with infinitely many values.
-- Used to skip pattern exhaustiveness/redundancy analysis for CONSIDER expressions
-- on primitive types, since the analysis is designed for algebraic data types
-- with a finite, known set of constructors.
isPrimitiveType :: Type' Resolved -> Bool
isPrimitiveType ty = case ty of
  InfVar{} -> False  -- Unknown type, don't skip analysis
  TyApp _ tyRef [] ->
    -- NUMBER and STRING have infinitely many literal values; DATE likewise.
    -- Compare by Unique, not by name text: a USER-declared enum that merely
    -- happens to be called NUMBER/STRING/DATE is a perfectly ordinary sum
    -- type and must still be analysed (under the old name-based check, a
    -- partial match over such an enum silently skipped exhaustiveness
    -- checking whenever the type was reached via inference).
    -- BOOLEAN is deliberately NOT skipped: its TRUE/FALSE constructors are
    -- enumerable from 'entityInfo' (see 'constructorsInScopeFromEntityInfo'), so
    -- exhaustiveness analysis works correctly for it and catches a missing branch.
    getUnique tyRef `elem` [numberUnique, stringUnique, dateUnique]
  _ -> False

-- | @WAITUNTIL@ takes a DATE where it is written in the events of a dated
-- trace ('datedTraceList', Time Units U4), and a NUMBER everywhere else, as
-- its declared type says ('L4.TypeCheck.Environment.waitUntilInfo').
datedWaitUntil :: Resolved -> Type' Resolved -> Check (Type' Resolved)
datedWaitUntil rn t = do
  dated <- asks (.datedTraceList)
  pure case t of
    Fun a [MkOptionallyNamedType oa argName _] res
      | dated, getUnique rn == waitUntilUnique -> Fun a [MkOptionallyNamedType oa argName date] res
    _ -> t

inferEvent :: Event Name -> Check (Event Resolved, Type' Resolved)
inferEvent (MkEvent ann party action timestamp atFirst) = do
  partyT <- fresh (NormalName "party")
  actionT <- fresh (NormalName "action")
  party' <- checkExprExact ExpectRegulativePartyContext party partyT
  action' <- checkExprExact ExpectRegulativeActionContext action actionT
  -- Rung 3: an event's acting party must own the action it performs, so a
  -- @PARTY Drinker DOES eat@ event is rejected even though the union contract
  -- type accepts it. This is what makes cross-actor /driving/ actor-correct.
  checkRegulativeActorAgreement partyT party' (actionReadOfExpr action')
  -- on a dated trace's own event list, the stamp is a DATE (Time Units U4)
  dated <- asks (.datedTraceList)
  timestamp' <- if dated
    then checkExpr ExpectDatedTraceStampContext timestamp date
    else checkExpr ExpectRegulativeTimestampContext timestamp number
  pure (MkEvent ann party' action' timestamp' atFirst, event partyT actionT)

-- | The goal here is to not just infer the type of the named application,
-- but also to determine the order in which the arguments are actually being
-- supplied. This ordering is returned as well (and then stored in the
-- AST after type-checking, to be used by the evaluator).
--
-- The 'Bool' says the site takes no @TYPICALLY@ default ('siteTakesNoDefault'),
-- because the callee was chosen over another rule of its name that could also
-- take what the site writes.
inferAppNamed :: Bool -> Resolved -> Type' Resolved -> [NamedExpr Name] -> Check ([(Int, NamedExpr Resolved)], Type' Resolved)
inferAppNamed noDefault r (Fun _ onts t) nes = do
  ornes <- supplyAppNamed noDefault r (zip [0 ..] onts) nes
  pure (ornes, t)
inferAppNamed _noDefault r t nes = do
  -- A definition with no parameters of its own can still be applied to named
  -- arguments, provided every one of them supplies a SECTION BINDER (R1). It
  -- has no function type yet because the parameters discharge gives it are a
  -- whole-module fact ('L4.Discharge'), unknown while this body is checked;
  -- what the site is asking for is a value of the definition's own type with
  -- some of its implicit inputs pinned, so that is the type it gets.
  allBinders <- traverse (isSectionBinderSupply . (\ (MkNamedExpr _ n _) -> n)) nes
  if not (null nes) && and allBinders
    then do
      ornes <- traverse (implicitSupply r) nes
      pure (ornes, t)
    else do
      addError (IllegalAppNamed r t)
      v <- fresh (NormalName "v")
      pure ([], v) -- TODO: This is unnecessarily lossy. We could still check the expressions and treat all names as out of scope.

-- | @T WITHAL@ (TYPICALLY-ONE-BEHAVIOUR-SPEC.md T1, ARCHAISM): the record @T@
-- built with EVERY field's @TYPICALLY@ default, and nothing written.
--
-- It is checked as @T WITH@ followed by every field's default and comes out as
-- exactly that: the arguments are the same 'DefaultFill'ed ones a @WITH@ that
-- omits the fields gets ('fillDefaults'), so the evaluator, the exporters, the
-- ladder and the NLG already do with it what they do with those, and
-- both presumption modes list each as @WITH T: field@ with no second path.
--
-- A field with no default is an error that names it ('IncompleteWithal'): the
-- spelling asks for every default, so a field that has none is the author
-- being told the record is not defaulted all the way down.
--
-- Constructors with fields only, and a refusal for anything else, because what
-- is not ruled stays loud: @WITHAL@ on a rule is not offered ('WithalOnRule'),
-- and neither is it on an alternative that carries nothing
-- ('WithalOnPlainAlternative'). An alternative that carries data is built as a
-- record is, because its payload fields take their @TYPICALLY@ defaults as a
-- record's fields do (Lane C L7, ruled 2026-10-12): @Rect WITHAL@ gives
-- every payload field its default, and a field with none is the same
-- 'IncompleteWithal' error.
--
-- __How a constructor with fields is told from those: by its declaration.__ One
-- declared in this module is found among 'declareDeclarations' as a
-- @RecordDecl@ whose constructor this is, or an @EnumDecl@ with a constructor
-- of this name that carries fields; one from an @IMPORT@ is found in the table
-- that 'recordInputDefaults' builds from the same declaration, which has an
-- entry for every record constructor and every enum constructor that carries
-- data, empty or not. Presence in the table alone would not do for this
-- module's own: 'withCheckedFieldDefaults' installs their entries AFTER the
-- field defaults are checked, and 'scanFunSigModule' checks a rule's @GIVEN@
-- defaults before it, so in @inner IS AN Inner TYPICALLY (Inner WITHAL)@ the
-- table has no entry for @Inner@ yet and a record was reported as "one of the
-- alternatives of a type declared with ONE OF" (review; the fixture that
-- showed it has since been deleted with WITHAL).
--
-- That early state, a constructor of this module whose defaults are not
-- installed yet, says nothing and gives the constructor's result type. It is reachable only while a
-- @TYPICALLY@ default is being checked, and 'checkTypically' rejects every named
-- application there as no literal ('TypicallyValueNotALiteral'), so the author
-- is told, once, and in words that are true; a second error here about fields
-- with "no default" would be false.
--
-- At an overload it refuses too ('WithalOverloaded'): @WITH@ names fields,
-- which is what lets a site choose between two definitions of one name, and
-- @WITHAL@ names none, so a default must not be what decides. Every candidate
-- then fails and what the author reads is the ambiguity error that follows
-- ("there are multiple definitions"; the fixture that showed it has since been
-- deleted with WITHAL); the text
-- of 'WithalOverloaded' itself never reaches the author. The guard is NOT dead
-- code. For a record with at least one field, 'fillDefaults' already withholds
-- the defaults at an overload, so the record's own branch fails too and the
-- guard changes nothing visible (measured with it switched off, before the O3
-- rule below was spliced in). For a record with NO field there is nothing to
-- withhold: the record's branch succeeds with @([], t)@, the rule's branch
-- fails with 'WithalOnRule', and the site would resolve to the record by
-- elimination, which is what the guard prevents (@DECLARE Marker HAS@ beside a
-- rule @Marker@ with one input).
--
-- The flag @overloaded@ is the name-level test, not O3's: the call site in
-- 'inferExpr'' hands this function @not (null nameRivals)@ and does not ask
-- 'siteTakesNoDefault'. O3 withholds a default only when a rival FITS the
-- values a site writes, and @WITHAL@ writes none, so there is nothing for the
-- narrower rule to narrow with; and 'siteTakesNoDefault' is silent for a record
-- that has no defaulted field, which is the case the guard exists for. So an
-- overload is refused here exactly as it was before O3. That was checked on
-- the combined tree by the goldens of a fixture that has since been deleted
-- with WITHAL and a record with no field beside a rule of one input, not by switching the guard
-- off again.
-- | Could a @TYPICALLY@ default be written for a field of this type? A default
-- is a literal ('isTypicallyLiteral'): a number or a string, or a nullary
-- constructor (TRUE, FALSE, NOTHING, a constructor of an enumeration). So a field
-- of a type that has no such value, a record that has fields, or a date, can
-- never take one, and an error that tells the author to give it a default sends
-- them somewhere that cannot work. The test is the checker's own: is there a
-- nullary constructor whose result is the field's type. Every doubt answers
-- 'True', so the message still offers a default where it might work.
fieldTakesLiteralDefault :: Type' Resolved -> Check Bool
fieldTakesLiteralDefault ty = case resultTypeHeadUnique ty of
  Nothing -> pure True
  Just u
    | u `elem` [numberUnique, stringUnique] -> pure True
    | otherwise -> do
        info <- asks (.entityInfo)
        pure (any (nullaryConstructorOf u) (Map.elems info))
 where
  nullaryConstructorOf u (_, entity) = case entity of
    KnownTerm cty Constructor -> isNullary cty && resultTypeHeadUnique cty == Just u
    _                         -> False
  isNullary = \ case
    Forall _ _ t -> isNullary t
    Fun {}       -> False
    _            -> True

inferWithal :: Bool -> Resolved -> Type' Resolved -> Check ([(Int, NamedExpr Resolved)], Type' Resolved)
inferWithal overloaded r t = do
  mFields <- asks (Map.lookup (getUnique r) . (.visibleInputDefaults))
  declared <- asks (.declareDeclarations)
  let ownConstructor = any (declaresConstructorWithFields . (.payload)) (Map.elems declared)
  case (resolvedTermKind r, mFields) of
    -- A name that is not in scope has been reported as that, and what it would
    -- have been is not known: a second error here would only be noise (the name
    -- of a type that is not a record lands here, since only terms resolve).
    _ | OutOfScope {} <- r                -> pure ([], t)
    _ | overloaded                        -> refuse WithalOverloaded
    (Just Constructor, Just _) -> case t of
      Fun _ onts res -> do
        (missing, fills) <- fillDefaults overloaded r (zip [0 ..] onts)
        unless (null missing) $ do
          canDefault <- traverse (\ (MkOptionallyNamedType _ _ fty) -> fieldTakesLiteralDefault fty) missing
          addError (IncompleteWithal r (zip missing canDefault))
        pure (fills, res)
      -- A record with no fields has nothing to default.
      _ -> pure ([], t)
    -- This module's own constructor, its defaults not installed yet: see above.
    (Just Constructor, Nothing)
      | ownConstructor                    -> pure ([], resultOf t)
      -- Not in the table and not declared here: an alternative that carries
      -- nothing, which has no entry. One that carries fields would have one.
      | otherwise                         -> refuse WithalOnPlainAlternative
    _                                     -> refuse (WithalOnRule (everyInputHasDefault t mFields))
 where
  refuse why = do
    addError (IllegalWithal r why)
    v <- fresh (NormalName "v")
    pure ([], v)
  resultOf = \ case
    Fun _ _ res -> res
    other       -> other
  -- a rule all of whose inputs carry a default: no call can leave them all to it
  everyInputHasDefault ty mFields = case (ty, mFields) of
    (Fun _ onts _, Just ds) | not (null onts) ->
      all (\ (MkOptionallyNamedType _ mn _) -> maybe False (\ i -> Map.member (getUnique i) ds) mn) onts
    _ -> False
  declaresConstructorWithFields = \ case
    MkDeclare _ _ _ (RecordDecl _ (Just con) _) -> getUnique con == getUnique r
    MkDeclare _ _ _ (EnumDecl _ cds)            -> or [ getUnique con == getUnique r | MkConDecl _ con (_ : _) <- cds ]
    _                                           -> False

-- | What the checker stamped on a resolved name when it looked it up: whether
-- it is a constructor, a rule, a field selector, and so on.
resolvedTermKind :: Resolved -> Maybe TermKind
resolvedTermKind r = case getActual r of
  MkName cAnn _ -> case cAnn.extra.resolvedInfo of
    Just (TypeInfo _ mk) -> mk
    _                    -> Nothing

-- | Could a candidate of this type be what a named application means, going by
-- the names alone? It is the first test a callee's rivals have to pass for the
-- callee to count as an overload ('overloadedCallees'); 'rivalFitsSite' then
-- asks whether the values the site writes fit the types. It only has to be wide
-- enough never to let a default decide between two readings of a site; it never
-- says a candidate WILL take it. A function takes named inputs if any of its
-- parameters is named, so a record field selector, @FUNCTION FROM Order TO
-- NUMBER@ with nothing to name, is no rival to a rule that shares its name
-- (review silent N2, rulings R2-1). A candidate that is not a function takes a
-- named site only when every name the site gives is a section binder
-- ('inferAppNamed'), so a bare definition beside a rule is a rival only to such
-- a site. A type still being inferred is a rival, to stay on the loud side.
couldTakeNamedSite :: Bool -> Type' Resolved -> Bool
couldTakeNamedSite binderOnly = \ case
  Forall _ _ t -> couldTakeNamedSite binderOnly t
  Fun _ onts _ -> any (\ (MkOptionallyNamedType _ mn _) -> isJust mn) onts
  InfVar {}    -> True
  _            -> binderOnly

-- | Does this named site take no @TYPICALLY@ default, because another rule of
-- the callee's name could take what the site writes? (Decision O3.)
--
-- R8 does not rule on overloads, and a default must never decide which of two
-- rules an under-specified site means: with @scaled(rate TYPICALLY 3, base)@ and
-- @scaled(base, factor)@ in scope, @scaled WITH base IS 10@ was ambiguous
-- before W4, and must not quietly become the first @scaled@, run on a presumed
-- rate, when the author meant the second and forgot @factor@. But it IS
-- decided when the written values settle the choice. So, for the callee this
-- branch of the search is on, the default is withheld exactly when some rival
-- (the other rules in the running, 'overloadedCallees', already filtered by
-- 'couldTakeNamedSite' to those that could take the site by name) FITS the
-- site: no value the site writes for one of the rival's inputs fails to check
-- against that input's type ('rivalFitsSite'). A name the rival does not have
-- does NOT rule it out: a misspelt input would otherwise make the rule that has
-- the right spelling look like the only reading, and run it on a presumed value.
-- A rival that fits need not be complete, and needs no default of its own: that
-- is what keeps the first example ambiguous, and what keeps @f WITH a IS 5@
-- answering with the @f@ that takes @a@ alone, when another @f@ would take it by
-- a default for @b@. Where no rival fits, this branch is the only reading and
-- takes its defaults like a rule that has no namesake.
--
-- Nothing is decided, and nothing is checked, unless the site leaves out an
-- input that has a default; any other site is unchanged. Every doubt answers
-- 'True' ('rivalFitsSite'), which is the answer that withholds the default.
--
-- One exception, for a rival that fits only through a binding of a later
-- section that is not inferred yet ('speculateOwn' says it does not fit): the
-- default is taken if the callee itself fits through what the site's own section
-- binds, as spec §12, FIX D says (legalese/l4-ide#1352). If it does not, the rival
-- counts, since then it may be the only reading, as it is with the rule of a later
-- section that FIX D keeps; and a doubt about the callee counts the same way, a
-- callee whose type is not inferred yet among them.
siteTakesNoDefault :: Resolved -> Type' Resolved -> [NamedExpr Name] -> [Type' Resolved] -> Check Bool
siteTakesNoDefault _      _ _   [] = pure False
siteTakesNoDefault callee t nes rivals = do
  defaults <- asks (Map.findWithDefault Map.empty (getUnique callee) . (.visibleInputDefaults))
  let written = [ n | MkNamedExpr _ n _ <- nes ]
      leavesOutDefault = case t of
        Fun _ onts _ ->
          or [ Map.member (getUnique n') defaults
             | MkOptionallyNamedType _ (Just n') _ <- onts
             , not (any (\ w -> rawName w == rawName (getOriginal n')) written)
             ]
        _ -> False
  if leavesOutDefault
    then do
      anyFit <- anyFits (rivalFitsSite callee nes) rivals
      if not anyFit
        then pure False
        else do
          -- A rival that fits only through a later section's binding of a
          -- name, not inferred yet when this is checked, does not withhold the
          -- default of a callee that fits through what the site's own section
          -- binds (spec §12, FIX D: it never out-competes an ancestor,
          -- legalese/l4-ide#1352). Where the callee itself fits only through
          -- a later section's binding, or not at all, as with a name of the
          -- section that fits neither rule, the rival counts as before.
          ownFit <- anyFits (fitsSiteBy speculateOwn True callee nes) rivals
          if ownFit
            then pure True
            else do
              t' <- applySubst t
              if hasInfVarKey (typeKey t')
                -- the callee is not inferred yet: it may be a rule of a
                -- later section, which fits only through that section
                then pure True
                else not <$> fitsSiteBy speculateOwn False callee nes t
    else pure False
  where
    anyFits _    []       = pure False
    anyFits fits (r : rs) = do
      ok <- fits r
      if ok then pure True else anyFits fits rs

-- | Could this rival take what the site writes? Each written value whose name is
-- an input of the rival is checked against the type of that input,
-- speculatively ('speculate'): the rival is not chosen, and nothing the check
-- does survives. Only a value that fails its check rules the rival out. A name
-- the rival does not have rules nothing out, and nor does a rival that is
-- missing inputs: the rival need not be complete.
--
-- Anything this cannot tell answers 'True': a rival whose type is not a function
-- (a type still being inferred, or a bare definition at a binder-only site), and
-- a written value that itself contains a named call ('containsNamedCall'), which
-- is not checked. That last bound is what keeps the work linear: each such value
-- would otherwise be checked again, here, at every rival and on every branch of
-- the search, and a value with a named call in it checks its own again, so a
-- call nested d deep cost about 3^d checks (measured 2026-10-11, ok/typically-
-- overload-nested.l4: depth 14 took 53s, against 0.35s with the value left
-- alone; depth 16 was killed at 130s). Left alone, such a value is checked once
-- per branch, as it was before this rule.
rivalFitsSite :: Resolved -> [NamedExpr Name] -> Type' Resolved -> Check Bool
rivalFitsSite = fitsSiteBy speculate True

-- | Could a rule of this type take what the site writes, asking with the given
-- 'speculate' or 'speculateOwn'? The 'Bool' is the answer for every doubt (a
-- value that is a named call, a type that is no function): 'True' for a rival,
-- which withholds the default, 'False' when it is the callee that is asked about.
fitsSiteBy :: (Check Bool -> Check Bool) -> Bool -> Resolved -> [NamedExpr Name] -> Type' Resolved -> Check Bool
fitsSiteBy _ doubt _ nes _
  | all (\ (MkNamedExpr _ _ e) -> containsNamedCall e) nes = pure doubt
fitsSiteBy speculation doubt callee nes rival = speculation do
  rt <- instantiate rival >>= applySubst
  case rt of
    Fun _ onts _ -> go (zip [0 :: Int ..] onts) nes
    _            -> pure doubt
  where
    go _    []                             = pure True
    go onts (MkNamedExpr _ n e : rest) =
      case lookupOptionallyNamedType n onts of
        Just (_, n', t, onts')
          | containsNamedCall e -> go onts' rest
          | otherwise -> do
              _ <- checkExpr (ExpectNamedArgContext callee n') e t
              go onts' rest
        Nothing -> go onts rest

-- | Is a call that names its inputs anywhere in this expression, itself
-- included? A record construction (@Order WITH total IS 50@) is one, since the
-- parser does not tell it from a rule's call, so a value that builds a record
-- is left unchecked too (on the loud side).
containsNamedCall :: Expr Name -> Bool
containsNamedCall = \ case
  AppNamed {} -> True
  e           -> Optics.anyOf (Optics.cosmosOf (gplate @(Expr Name))) isAppNamed e
 where
  isAppNamed = \ case
    AppNamed {} -> True
    _           -> False

-- | Is this name one the module's section-level @GIVEN@s bind?
--
-- The read-set that decides whether the CALLEE actually reads it is a
-- whole-module fact and is checked after type checking; here we only separate
-- "a binder the writer is pinning" from "a misspelt parameter name", which
-- keeps the existing typo guard.
isSectionBinderSupply :: Name -> Check Bool
isSectionBinderSupply n = do
  binders <- asks (.sectionBinderNames)
  pure (Set.member (rawName n) binders)

-- | Check one named argument that supplies a section binder, against the type
-- the binder was declared with. The index recorded is 'implicitSupplyIndex':
-- the binder's position among the callee's discharged parameters is not known
-- until 'L4.Discharge' computes the read-set.
implicitSupply :: Resolved -> NamedExpr Name -> Check (Int, NamedExpr Resolved)
implicitSupply callee (MkNamedExpr ann n e) = do
  mBinder <- sectionBinderFor n
  (rn, pt) <- maybe (resolveTerm n) pure mBinder
  t <- instantiate pt
  re <- checkExpr (ExpectNamedArgContext callee rn) e t
  pure (implicitSupplyIndex, MkNamedExpr ann rn re)

-- | The type the section binder this supply is FOR was declared with.
--
-- R-X2 (smucclaw\/l4-ide#956). 'implicitSupply' used to check the value against
-- @resolveTerm@'s answer, and @resolveTerm@ answers in the CALLER's scope: with
-- two sibling sections each declaring @rate@, the caller's is the one it finds,
-- and the value is then delivered by unqualified spelling
-- ('L4.Discharge.suppliesBinder') to the callee's, whose declared type nothing
-- ever consulted. Measured on this tree before the fix: a @STRING@ supplied to
-- a @GIVEN rate IS A NUMBER@ passed @l4 check@ clean and died in @l4 run@ as an
-- @Internal error ... running bin op with invalid operation \/ value
-- combination@ — a type error escaping the type checker as a bug report.
--
-- __WHICH binder: only ever the module's ONE binder of that spelling__, and
-- 'Nothing' the moment there are two. That restriction is not caution, it is
-- the only sound rule available here. The binder that actually receives the
-- value is decided by 'L4.Discharge.suppliesBinder', which matches the spelling
-- against the CALLEE's READ-SET — a whole-module fact that does not exist yet
-- while this body is being checked. With one binder of the spelling in the
-- module, the read-set can hold no other, so the two questions cannot disagree.
--
-- An earlier version of this function guessed at the read-set by ranking the
-- candidates by 'sectionProximity' from the callee's own section. An
-- adversarial pass broke it in one probe on 2026-09-08: a callee under one
-- heading that reads a binder declared under ANOTHER — transitively, through a
-- helper — takes the value from the read-set's binder, while proximity picks
-- its own section's. The checker then validated against a type nothing would
-- receive, rejecting a program that worked and accepting one that crashed. It
-- is #956 moved, not fixed.
--
-- So 'Nothing' — leaving today's behaviour in place — in three cases: the
-- spelling names no section binder in this module; two or more binders share
-- the spelling (which includes the TDNR overload of @ok\/section-given-tdnr.l4@
-- and @ok\/misc.l4@, where 'resolveTerm''s type-directed answer is the right
-- one anyway); or the binder was declared without a type. **The two-binder case
-- is therefore a KNOWN, DOCUMENTED gap**: the type check does not reach it, and
-- closing it needs the read-set at check time, which is R-X3's closure work.
--
-- __Why the declared type is read off the PARSE and not the environment.__
-- 'L4.Desugar.elaborateSectionBinder' gives the binder a 0-ary @ASSUME@ with an
-- empty 'GivenSig', and 'mergeResultTypeInto' drops the declared type for
-- exactly that shape, so the entity the module-wide signature scan installs
-- carries an inference variable until that @ASSUME@'s own body is inferred, in
-- declaration order. A supply site in an EARLIER section would therefore
-- unify against — and poison — an unsolved variable instead of checking against
-- a type. 'L4.Desugar.collectSectionBinderDecls' reads the parse, which is
-- order-independent; 'inferType' resolves it here, and every @DECLARE@ it can
-- mention is already in scope ('withScanTypeAndSigEnvironment' scans
-- declarations before any signature or body).
sectionBinderFor :: Name -> Check (Maybe (Resolved, Type' Resolved))
sectionBinderFor n = do
  decls <- asks (.sectionBinderDecls)
  case Map.findWithDefault [] (rawName n) decls of
    [d] -> binderEntity d
    _   -> pure Nothing
 where
  -- The binder as the environment knows it, paired with its declared type.
  --
  -- Matched by the source range of the @GIVEN@-line occurrence: the elaboration
  -- reuses that very 'Name' as its 'AppForm' head
  -- ('L4.Desugar.elaborateSectionBinder'), and a 'SrcRange' carries its module,
  -- so the range is an identity rather than a heuristic. 'Nothing' if the binder
  -- was declared without a type, or if the range fails to single out one
  -- entity — both leave 'resolveTerm' in charge.
  binderEntity d =
    case d.declaredType of
      Nothing -> pure Nothing
      Just ty -> do
        -- In the BINDER's section, not the supply site's. A type name can be
        -- declared per section, so @GIVEN r IS A Rate@ under one heading and a
        -- @DECLARE Rate@ under another are two different types, and resolving
        -- the binder's own type in the caller's scope silently picks the
        -- caller's @Rate@. Found by an adversarial pass, 2026-09-08.
        rt <- local (\ e -> e { sectionStack = d.sectionPath }) (inferType ty)
        cands <- lookupRawNameInEnvironment (rawName n)
        case [ (u, o, tk)
             | (u, o, KnownTerm _ tk) <- cands
             , rangeOf o == rangeOf d.binderName
             ] of
          [(u, o, tk)] -> do
            n' <- setAnnResolvedType rt (Just tk) n
            pure (Just (Ref n' u o, rt))
          _ -> pure Nothing

-- | What a named site left out, split into the inputs or fields that take
-- their @TYPICALLY@ default (with the argument that supplies it) and those that
-- do not, which are missing. Shared by a @WITH@ that runs out of written
-- arguments ('supplyAppNamed') and by @T WITHAL@ ('inferWithal'), which writes
-- none: the two differ only in how they report a missing one, so the default a
-- field takes cannot differ between them.
fillDefaults
  :: Bool
  -> Resolved
  -> [(Int, OptionallyNamedType Resolved)]
  -> Check ([OptionallyNamedType Resolved], [(Int, NamedExpr Resolved)])
fillDefaults noDefault r onts = do
  -- What the site left out. An input or field that declares a TYPICALLY is not
  -- missing: it takes its default (TYPICALLY-ONE-BEHAVIOUR-SPEC.md W4 for a
  -- rule's inputs, W5 for a record's fields). Only a NAMED site gets here, so
  -- R8 rule 1 holds without being checked: a positional site never reaches
  -- this function and keeps its arity error.
  --
  -- Except at an overload that the inputs the site writes do not settle. R8
  -- does not rule on them, and taking a default there would turn a site that
  -- was ambiguous (another rule of the name could also take what is written)
  -- into one that quietly chooses the candidate whose default fills the gap and
  -- runs it on a presumed value, with nothing said. Such a site stays as it was
  -- before W4: it needs every input written out ('siteTakesNoDefault').
  defaults <-
    if noDefault
      then pure Map.empty
      else asks (Map.findWithDefault Map.empty (getUnique r) . (.visibleInputDefaults))
  let
    fillFor (i, MkOptionallyNamedType _ (Just n') _)
      | Just d <- Map.lookup (getUnique n') defaults = Right (i, defaultNamedExpr n' d)
    fillFor (_, ont) = Left ont
  pure (partitionEithers (map fillFor onts))

supplyAppNamed :: Bool -> Resolved -> [(Int, OptionallyNamedType Resolved)] -> [NamedExpr Name] -> Check [(Int, NamedExpr Resolved)]
supplyAppNamed _noDefault _r []   [] = pure []
supplyAppNamed  noDefault  r onts [] = do
  (missing, fills) <- fillDefaults noDefault r onts
  unless (null missing) $
    addError (IncompleteAppNamed r missing)
  pure fills
supplyAppNamed  noDefault r onts (ne@(MkNamedExpr ann n e) : nes) =
  case lookupOptionallyNamedType n onts of
    Just (i, n', t, onts') -> do
      rn <- ref n n'
      re <- checkExpr (ExpectNamedArgContext r rn) e t
      rnes <- supplyAppNamed noDefault r onts' nes
      pure ((i, MkNamedExpr ann rn re) : rnes)
    Nothing -> do
      -- Not one of the callee's own parameters. Under R1 it may still be a
      -- section binder the callee reads, in which case the site is overriding
      -- an implicit for the callee's subtree; 'onts' is unchanged, because a
      -- binder consumes none of the declared parameters and the rest of the
      -- site must still supply them all.
      isBinder <- isSectionBinderSupply n
      if isBinder
        then do
          orne <- implicitSupply r ne
          rnes <- supplyAppNamed noDefault r onts nes
          pure (orne : rnes)
        else do
          (i, rn, t, onts') <- findOptionallyNamedType n onts
          re <- checkExpr (ExpectNamedArgContext r rn) e t
          rnes <- supplyAppNamed noDefault r onts' nes
          pure ((i, MkNamedExpr ann rn re) : rnes)

-- | Check the field list of a @BUT WITH@ (RECORD-UPDATE-SPEC R3/R4).
--
-- The difference from 'supplyAppNamed' is the whole feature: this one does NOT
-- complain about the parameters that are left over, because carrying them
-- through from the base is what an update means. Everything else is deliberately
-- the same call — 'findOptionallyNamedType' consumes the matched field, reports
-- a supplied COMPUTED field as such ('SuppliedComputedField', R4) and an unknown
-- one as out of scope, exactly as construction does.
--
-- There is no section-binder path here: a @BUT WITH@ field is a field of the
-- record being rebuilt or it is nothing, so R1's implicit-supply reading (which
-- 'supplyAppNamed' has to consider for a function head) cannot arise.
supplyUpdateFields
  :: Resolved
  -> [(Int, OptionallyNamedType Resolved)]
  -> [NamedExpr Name]
  -> Check [NamedExpr Resolved]
supplyUpdateFields r allOnts = go allOnts
 where
  -- 'onts' shrinks as fields are matched, so a name still in the FULL list but
  -- no longer in the remaining one is the second mention of a field already
  -- written. 'DuplicateUpdateField' has been reported for it; check its value
  -- against the field's declared type anyway (so a wrong value is reported on
  -- this pass too) and then drop it, rather than letting the miss fall through
  -- to 'findOptionallyNamedType' and be reported a second time as an unknown
  -- name. Construction does report it that way, and on a total field list the
  -- reading is at least defensible; on a partial one it is not.
  go _onts []                          = pure []
  go  onts (MkNamedExpr ann n e : nes) =
    case lookupOptionallyNamedType n onts of
      Just (_i, n', t, onts') -> do
        rn <- ref n n'
        re <- checkExpr (ExpectNamedArgContext r rn) e t
        (MkNamedExpr ann rn re :) <$> go onts' nes
      Nothing -> case lookupOptionallyNamedType n allOnts of
        Just (_i, n', t, _) -> do
          rn <- ref n n'
          _  <- checkExpr (ExpectNamedArgContext r rn) e t
          go onts nes
        Nothing -> do
          (_i, rn, t, onts') <- findOptionallyNamedType n onts
          re <- checkExpr (ExpectNamedArgContext r rn) e t
          (MkNamedExpr ann rn re :) <$> go onts' nes

-- | @LIST@ followed by nothing but a block of @•@ bullets (legalese\/l4-ide#1603).
--
-- The bullets are a list already ('L4.Parser.bulletBlock' makes the same 'List'
-- node a @LIST@ literal does, without the word), so @LIST@ above them makes a
-- list that holds one list, and @count@ of it is 1. Nobody who writes it means
-- that: the list of one list is written @LIST (LIST 1, 2)@, on one line. The test is made on
-- what was written, not on the tree: the inner list has no @LIST@ word and its
-- items begin with a bullet, so a @LIST@ in brackets, or a list that comes from
-- somewhere else, is not warned about. Decided by Claude 2026-12-30, pending
-- Meng's review.
warnListHoldsOnlyBullets :: Anno -> [Expr Name] -> Check ()
warnListHoldsOnlyBullets ann = \ case
  [List innerAnn items]
    | written Lexer.TKList ann
    , not (written Lexer.TKList innerAnn)
    , not (null items)
    , all (\ i -> bulleted (getAnno i)) items ->
        addWarning (ListHoldsOnlyBullets (rangeOf ann) (singleLines items))
  _ -> pure ()
 where
  tokensOf :: Anno -> [Lexer.TokenType]
  tokensOf a = [ t.payload | AnnoCsn _ c <- a.payload, t <- allClusterTokens c ]
  written kw a = Lexer.TKeywords kw `elem` tokensOf a
  bulleted a = Lexer.TSymbols Lexer.TBullet `elem` tokensOf a
  -- The items as the printer writes them, when each fits on one line: the
  -- message shows the bullets only then.
  singleLines items =
    let texts = map prettyLayout items
    in if any (Text.any (== '\n')) texts then [] else texts

-- | A @LET@ that gives a name which this file has as an input of a section, or
-- as a rule or an @ASSUME@ (IMPLICIT-PROPS-DESIGN section 11.13, ruling R9 of
-- 2026-09-04: "a @LET@ shadowing a name in scope stays an error";
-- legalese\/l4-ide#1587).
--
-- The section does not matter: a rule reads the inputs and the definitions of
-- every section of its file by their bare names, so a rule called from the
-- @LET@'s body can read the other one wherever it is written. The names are
-- those the file's text defines ('fileDefinitionNames'), not what the
-- environment finds, so a neighbour in the same @WHERE@ or @LET@ is not taken
-- for a rule of the file. Left alone are a name of an imported file, a
-- constructor or a field of a @DECLARE@, and a word of a mixfix rule, which the
-- ruling's wording would also cover (decided by Claude 2026-12-31, applying R9,
-- pending Meng's review). So is a name that the rule already has for something
-- of its own, such as an input: that is the one the @LET@ hides, whatever a
-- section has under the same name (legalese\/l4-ide#1676).
refuseLetOverFileName :: [LocalDecl Name] -> Check ()
refuseLetOverFileName ds = do
  inputs      <- asks (.sectionBinderDecls)
  definitions <- asks (.fileDefinitions)
  locals      <- asks (.localBindings)
  for_ (concatMap letNames ds) \ n -> do
    options <- lookupRawNameInEnvironment (rawName n)
    let hidesOwn = any (\ (u, _, _) -> u `Set.member` locals) options
    if | hidesOwn -> pure ()
       | any hasValue (Map.findWithDefault [] (rawName n) inputs) -> addError (LetOverSectionInput n)
       | rawName n `Set.member` definitions -> addError (LetOverFileDefinition n)
       | otherwise -> pure ()
 where
  letNames = \ case
    LocalDecide _ (MkDecide _ tysig appForm _) -> wholeName tysig appForm
    LocalAssume _ (MkAssume _ tysig appForm _ _) -> wholeName tysig appForm
  wholeName tysig appForm@(MkAppForm _ n _ _) = [ n | isNothing (extractMixfixInfo tysig appForm) ]
  -- an input that is a type has no value for the LET to differ from
  hasValue (MkSectionBinderDecl _ _ mty) = case mty of
    Just Type{} -> False
    _ -> True

-- | The names, @AKA@ names included, of the rules and @ASSUME@s that a file
-- defines in any of its sections, read off the parsed module. The words of a
-- rule in mixfix form are not here, unless a whole rule has the same name,
-- because a @LET@ named like one is accepted (legalese\/l4-ide#1127). An
-- @ASSUME@d type is not here either: it has no value for a @LET@ to differ from.
fileDefinitionNames :: Module Name -> Set RawName
fileDefinitionNames (MkModule _ _ sect) = goSection sect
 where
  goSection (MkSection _ _ _ _ decls) = foldMap goDecl decls
  goDecl = \ case
    Decide _ (MkDecide _ tysig appForm _) -> wholeNames tysig appForm
    Assume _ (MkAssume _ _ _ (Just Type{}) _) -> Set.empty
    Assume _ (MkAssume _ tysig appForm _ _) -> wholeNames tysig appForm
    Section _ s -> goSection s
    _ -> Set.empty
  wholeNames tysig appForm@(MkAppForm _ n _ maka) = Set.fromList $
    [ rawName n | isNothing (extractMixfixInfo tysig appForm) ]
      <> maybe [] (\ (MkAka _ ns) -> map rawName ns) maka

-- | The written inputs of a @WITH@ (or fields of a record being built) with the
-- second and later mention of a name taken out, each of those reported as
-- 'DuplicateNamedInput' at its own position.
--
-- Before this, a section input written twice used the first value and said
-- nothing about the second (legalese\/l4-ide#1577), and the rule's own input
-- written twice was refused only as an unknown name, because the first mention
-- had consumed the parameter. Both are one mistake: the program cannot know
-- which of the two values was meant. The repeated writings are still inferred,
-- so a mistake inside one is reported on this pass; they are dropped from the
-- node, which keeps no arguments of an erroneous call that anything could read.
-- A callee that is not in scope has its own error and nothing is added to it.
-- Decided by Claude 2026-12-30, pending Meng's review.
refuseRepeatedNamedInputs :: Resolved -> [NamedExpr Name] -> Check [NamedExpr Name]
refuseRepeatedNamedInputs callee nes = do
  let (firsts, repeated) = splitRepeatedNamedInputs nes
      isField = case resolvedTermKind callee of
        Just Constructor -> True
        _                -> False
  case callee of
    OutOfScope {} -> pure nes
    _ -> do
      for_ repeated \ (MkNamedExpr _ n e) -> do
        addError (DuplicateNamedInput n isField)
        void (inferExpr e)
      pure firsts

-- | The named inputs in order with the first writing of each name, and those
-- that repeat a name already written, in order.
splitRepeatedNamedInputs :: [NamedExpr Name] -> ([NamedExpr Name], [NamedExpr Name])
splitRepeatedNamedInputs = go Set.empty
  where
    go _ [] = ([], [])
    go seen (ne@(MkNamedExpr _ n _) : rest)
      | rawName n `Set.member` seen = let (fs, rs) = go seen rest in (fs, ne : rs)
      | otherwise = let (fs, rs) = go (Set.insert (rawName n) seen) rest in (ne : fs, rs)

-- | The names that occur more than once, each reported once, at the position of
-- the SECOND occurrence — which is the one the author should delete.
duplicateNames :: [Name] -> [Name]
duplicateNames = go Set.empty
  where
    go _    []       = []
    go seen (n : ns)
      | rawName n `Set.member` seen = n : go seen ns
      | otherwise                   = go (Set.insert (rawName n) seen) ns

-- | Resolve the type of a @BUT WITH@ base to the ONE constructor that rebuilds
-- it, and that constructor's declared fields (RECORD-UPDATE-SPEC R4).
--
-- Every rejection is a 'Left', because there is nothing sensible to carry
-- through in any of them:
--
--   * an inference variable — R3.2's fail safe: which constructor to rebuild is
--     not known yet, so say so rather than guess;
--   * a type with zero or two-or-more constructors in scope — an enum value
--     (@red BUT WITH …@) or a multi-arm sum (§5.3). This is stricter than
--     Haskell, which permits update over a multi-constructor type and fails at
--     runtime;
--   * a nullary constructor, i.e. a constructor whose type is not a function:
--     it has no fields at all;
--   * anything that is not a type application at the head — a function, a
--     forall, @TYPE@ itself.
--
-- A type SYNONYM standing in front of a record is expanded rather than
-- rejected; the fuel bounds a cycle arriving through an import, the same
-- reasoning as 'L4.TypeCheck.Unify.synonymExpansionFuel'.
updateBaseRecord
  :: Type' Resolved
  -> Check (Either CheckError (Resolved, [OptionallyNamedType Resolved]))
updateBaseRecord = go (0 :: Int)
  where
    go fuel t
      | fuel > 32 = pure (Left (UpdateHeadNotRecord t))
      | otherwise = case t of
          InfVar {} -> pure (Left (UpdateHeadTypeUnknown t))
          TyApp _ r args -> tryExpandTypeSynonym r args >>= \ case
            Just t' -> go (fuel + 1) t'
            Nothing -> do
              ei <- asks (.entityInfo)
              case Map.findWithDefault [] (getUnique r) (constructorsInScopeFromEntityInfo ei) of
                [ctor] -> case snd <$> Map.lookup (getUnique ctor) ei of
                  Just (KnownTerm cty Constructor) -> instantiate cty >>= \ case
                    Fun _ onts tres -> do
                      -- Pin the constructor's type parameters to the base's, so
                      -- that a field of a POLYMORPHIC record is checked against
                      -- the type the base actually has.
                      expect ExpectUpdateBaseContext t tres
                      pure (Right (ctor, onts))
                    _ -> pure (Left (UpdateHeadNotRecord t))
                  _ -> pure (Left (MissingEntityInfo ctor))
                _ -> pure (Left (UpdateHeadNotRecord t))
          _ -> pure (Left (UpdateHeadNotRecord t))

-- | The declared parameter this name supplies, if it is one of them, together
-- with the remaining parameters. Pure: unlike 'findOptionallyNamedType' it
-- reports nothing and resolves nothing, so a caller can act on the miss.
lookupOptionallyNamedType
  :: Name
  -> [(Int, OptionallyNamedType Resolved)]
  -> Maybe (Int, Resolved, Type' Resolved, [(Int, OptionallyNamedType Resolved)])
lookupOptionallyNamedType _ [] = Nothing
lookupOptionallyNamedType n ((i, MkOptionallyNamedType _ (Just n') t) : onts)
  | rawName n == rawName (getOriginal n') = Just (i, n', t, onts)
lookupOptionallyNamedType n (ont : onts) = do
  (i, n', t, onts') <- lookupOptionallyNamedType n onts
  pure (i, n', t, ont : onts')

findOptionallyNamedType :: Name -> [(Int, OptionallyNamedType Resolved)] -> Check (Int, Resolved, Type' Resolved, [(Int, OptionallyNamedType Resolved)])
findOptionallyNamedType n [] = do
  -- Check if this is a computed field that was stripped during desugaring
  cfMap <- asks (.computedFields)
  let rn' = rawName n
  case [() | (_recRn, flds) <- Map.toList cfMap, Set.member rn' flds] of
    (_ : _) -> addError (SuppliedComputedField n)
    []      -> pure ()
  v <- fresh (NormalName "v")
  rn <- outOfScope n v
  pure (0, rn, v, [])
findOptionallyNamedType n ((i, MkOptionallyNamedType _ (Just n') t) : onts)
  | rawName n == rawName (getOriginal n') = do
    rn <- ref n n'
    pure (i, rn, t, onts)
findOptionallyNamedType n (ont : onts) = do
    (i, rn, t, onts') <- findOptionallyNamedType n onts
    pure (i, rn, t, ont : onts')

-- | The argument a named application is given for an input or field it left
-- out, from that input's @TYPICALLY@ default.
--
-- It is built from nothing the author wrote: every annotation is empty, so no
-- token of the declaration the default was written in is re-read at the call
-- site, and the node has the shape the generic exactprint and semantic-token
-- traversals expect (a 'NamedExpr' holds two holes, one for the name and one
-- for the value). 'DefaultFill', on the value, is what says it was added.
defaultNamedExpr :: Resolved -> InputDefault -> NamedExpr Resolved
defaultNamedExpr binderRef d =
  MkNamedExpr
    (mkAnno [mkHoleWithSrcRangeHint Nothing, mkHoleWithSrcRangeHint Nothing])
    (Ref (MkName emptyAnno (rawName binderName)) (getUnique binderRef) binderName)
    (defaultValueAt fill d.value)
 where
  binderName = getOriginal binderRef
  fill = MkDefaultFill
    { owner      = rawName d.owner
    , binder     = rawName binderName
    , declaredAt = d.declaredAt
    }

-- | A checked default re-made as a value of its own, marked with the 'DefaultFill'
-- that says where it came from. A default is a literal or a nullary constructor
-- ('isTypicallyLiteral'), so those are the two shapes handled; anything else
-- would be a default the checker should already have refused, and is returned
-- as it is.
--
-- The resolved type the checker recorded on the node is kept: a consumer that
-- asks a field's value for its type should get one.
defaultValueAt :: DefaultFill -> Expr Resolved -> Expr Resolved
defaultValueAt fill = \ case
  Lit ann lit ->
    Lit (marked 1 ann) case lit of
      NumericLit _ r -> NumericLit emptyAnno r
      StringLit  _ t -> StringLit  emptyAnno t
  App ann n [] ->
    App (marked 2 ann) (bare n) []
  other -> other
 where
  marked :: Int -> Anno -> Anno
  marked holes ann =
    ann { range = Nothing, payload = replicate holes (mkHoleWithSrcRangeHint Nothing) }
      & annDefaultFill ?~ fill

  bare = \ case
    Def u n        -> Def u (blank n)
    Ref n u o      -> Ref (blank n) u o
    OutOfScope u n -> OutOfScope u (blank n)
  -- No source range and no tokens, but the name's RESOLVED INFO stays: it is
  -- what says the name is a constructor ('L4.Dmn.Lower.isConstructorKind'), and
  -- a consumer that renders a name by that fact (DMN's rule rows quote a string
  -- and leave a constructor bare) read an enum default as a variable that does
  -- not exist, so Camunda evaluated the field to null and reported success
  -- (review R-M1, 2026-10-03).
  blank (MkName a raw) = MkName (emptyAnno & annInfo %~ const (a ^. annInfo)) raw

-- | The second 'ExpectationContext' is the one a WHEN pattern is checked in
-- against the scrutinee's type (see 'checkConsider').
checkBranch :: ExpectationContext -> ExpectationContext -> Type' Resolved -> Type' Resolved -> Branch Name -> Check (Branch Resolved)
checkBranch ec patternEc tscrutinee tresult (MkBranch ann' (When ann pat) e)  = do
  (rpat', extends) <- checkPattern patternEc pat tscrutinee
  (rpat, re) <- extendKnownMany extends do
    re' <- checkExpr ec e tresult
    (,)
      -- See Note [Adding type information to all binders]
      <$> (traverse resolvedType =<< nlgPattern rpat')
      <*> nlgExpr re'
  pure $ MkBranch ann' (When ann rpat) re
checkBranch ec _patternEc _tscrutinee tresult (MkBranch ann' (Otherwise ann) e) = do
  re <- checkExpr ec e tresult
  MkBranch ann' (Otherwise ann)
    -- We have to resolve NLG annotations now because
    -- bound variables are brought into scope.
    -- In the 'Otherwise' case, there are no new variables, but
    -- for consistency, we still resolve the NLG annotations now.
    <$> nlgExpr re

checkPattern :: ExpectationContext -> Pattern Name -> Type' Resolved -> Check (Pattern Resolved, [CheckInfo])
checkPattern ec p t = checkPatternAt (Just t) ec p t

-- | 'checkPattern', where the slot that a pinned value is refused against (R7)
-- may differ from the type the pattern is unified with. The tail of a
-- @FOLLOWED BY@ is unified with the list its head makes, and its own head is
-- refused against the element type of the slot the whole list fills.
checkPatternAt :: Maybe (Type' Resolved) -> ExpectationContext -> Pattern Name -> Type' Resolved -> Check (Pattern Resolved, [CheckInfo])
checkPatternAt slot ec p t = errorContext (WhileCheckingPattern p) do
  (rp, rt, extend) <- inferPatternAt slot p
  -- R7: when R1 turned a bare name into a reference, the slot's own
  -- expectation context ("the 2nd input of function Pay is expected to be
  -- ...") is the wrong sentence: the reader needs to be told that the name
  -- was READ AS A REFERENCE, and that there are two ways to fix it. A
  -- rewritten @PatApp n []@ is the only pattern that comes back as a
  -- 'PatExpr' it did not go in as, so the test is local and cheap.
  ec' <- case (p, rp) of
    (PatApp _ n [], PatExpr _ _) -> do
      inAction <- inActionPattern
      pure (if inAction then ExpectActionPatternReferenceContext n else ec)
    _ -> pure ec
  expect ec' t rt
  pure (rp, extend)

-- Note: PatVar doesn't really get produced by the parser. We replace
-- PatApps that are not in scope with PatVar applications here in the
-- scope and type checker.
inferPattern :: Pattern Name -> Check (Pattern Resolved, Type' Resolved, [CheckInfo])
inferPattern = inferPatternAt Nothing

-- | 'inferPattern', for a pattern that fills a slot of the given type, where
-- the type is known. A pinned value in an argument slot of a regulative action
-- is refused when the slot holds a function (R7), whatever the value's own type
-- turns out to be: a name defined further down the file has no type yet when
-- the action is checked, and the slot is what says it cannot be compared.
inferPatternAt :: Maybe (Type' Resolved) -> Pattern Name -> Check (Pattern Resolved, Type' Resolved, [CheckInfo])
inferPatternAt _slot g@(PatVar _ann n)      = errorContext (WhileCheckingPattern g) do
  inferPatternVar n
inferPatternAt slot g@(PatApp ann n [])   = errorContext (WhileCheckingPattern g) do
  -- R1 lives here. Outside a regulative action this is the old behaviour
  -- verbatim: try the constructor reading, else bind a fresh name. Inside
  -- one, 'actionNameReading' decides, and a name that resolves to something
  -- becomes a reference instead of silently shadowing it.
  pos <- asks (.actionPatternPos)
  case pos of
    NotInActionPattern -> asBinder
    _ -> actionNameReading n >>= \ case
      ReadsAsConstructor              -> asBinder
      ReadsAsConstructorShadowingTerm -> asBinder
      -- A name that nothing answers to is a new name, which any value meets and
      -- which stands for it. Not so a name with a heading before it: that says
      -- where the thing is defined. Read as a new name, @MUST \`Salle\`.ship@,
      -- for a heading @Sale@ misspelled, was met by any act at all, with no
      -- message (legalese\/l4-ide#1720).
      ReadsAsBinder
        | QualifiedName {} <- rawName n -> do
            addError (ActionNameNotUnderHeading n)
            u <- newUnique
            patTy <- fresh (NormalName "p")
            pure (PatVar (mkAnno [mkHoleWithSrcRange n]) (OutOfScope u n), patTy, [])
        | otherwise -> asBinder
      ReadsAsLexicalReference -> keepAsPlaceholder pos (functionsOnly pos asReference)
      ReadsAsOuterReference
        -- R5: a notice, never a request. Argument position only — a bare
        -- action NAME denoting a module-level action is the ordinary idiom
        -- at the head, and the head's declared type already catches a
        -- mis-capture.
        --
        -- Written after the reference is checked, and only along an outcome
        -- in which that check found no error. The notice says the name
        -- "refers to" the thing; beside an error that says the checker could
        -- not choose between two things of that spelling, or that the thing
        -- cannot be compared, it would say the opposite. It names the thing
        -- the reference resolved to, read off the checked pattern: a name
        -- that has several meanings is resolved by type, and the first of
        -- them is not necessarily the one the rule uses.
        | pos == InActionArgument ->
            keepAsPlaceholder pos $
              functionsOnly pos $
                asReference `afterIfClean` \ (rpat, _, _) -> case rpat of
                  PatExpr _ (App _ r []) -> addError (ActionPatternReference n (getOriginal r))
                  _                      -> pure ()
        | otherwise -> asReference
  where
    -- An argument that names a function, or another value that cannot be
    -- compared, is refused, and the rule is wrong however its later parts read.
    -- Where the place the argument fills holds a value that can be compared, a
    -- number say, the author's name is still a name for that value, as it is
    -- when nothing is refused: a use of it in the @PROVIDED@ or after @HENCE@ is
    -- that value. Without the binding the name would find what it was refused
    -- as, and whatever else has its spelling, and report a choice between them,
    -- and the operator it is compared by would be reported as a choice of its
    -- own: the refusal is the one error.
    --
    -- The name is bound whatever it is refused as and whatever has its spelling
    -- (a field of a record, a function of the file, a rule's input or a @WHERE@
    -- local, an imported function), but only where the type of the place is
    -- settled and holds no function. Where it holds a function, a list of
    -- functions, or a type that is still a variable, the name the author
    -- wrote is as likely the function itself, and a binding at the place's type
    -- would be a second candidate of the function's own type: the name would be
    -- reported as a choice between the two wherever it is used again, and a
    -- later argument that repeats it would be refused against the binding. The
    -- name is left as it was refused.
    --
    -- This changes what the rest of the rule reports, and not whether this
    -- pattern is refused: the binding is added only to an outcome that already
    -- carries the refusal.
    --
    -- The binding is made by 'makeKeptPlaceholder', which marks it for
    -- 'extendKnownBound': there it is recorded in 'CheckEnv.keptPlaceholders',
    -- so that it does not shadow a function of the same spelling that the rule
    -- applies.
    keepAsPlaceholder pos m
      | pos == InActionArgument =
          afterIfReported isRefusedAsNotComparable m \ (rpat, patTy, extends) -> do
            comparable <- maybe (pure False) settledAndComparableNow slot
            if not comparable
              then pure (rpat, patTy, extends)
              else do
                rn <- def n
                pure (rpat, patTy, extends <> [makeKeptPlaceholder rn (KnownTerm patTy Local)])
      | otherwise = m

    isRefusedAsNotComparable = \ case
      ActionPatternNotComparable {}      -> True
      ActionPatternNotComparableNames {} -> True
      ActionPatternNotComparableSlot {}  -> True
      ActionPatternNotComparableHolds {} -> True
      _                                  -> False

    -- In an argument slot, a field of the action is a placeholder, so a name
    -- whose meanings other than field selectors (and constructors) are all
    -- functions has only functions to mean, and none of them can be compared.
    -- The refusal is then the one diagnostic, whichever function the name is:
    -- with one function the reference is resolved with the field's selector
    -- out of the environment, which leaves the function alone, and the
    -- pattern is refused where it is checked; with several (the prelude's two
    -- @max@) the checker does not choose between them and need not. A name
    -- with a meaning that is not a function is a reference to that meaning,
    -- resolved among the meanings that are not field selectors: a field beside a
    -- value of another type is not reported as an ambiguity between the two,
    -- since the field is a placeholder and not one of the meanings the
    -- reference has.
    functionsOnly pos ifNot
      | pos == InActionArgument = actionArgumentFunctions n >>= \ case
          []                 -> withoutSelectorsNamed n ifNot
          [_]                -> withoutSelectorsNamed n ifNot
          fns@(lead : _ : _) -> refuseFunctions lead fns
      | otherwise = ifNot

    -- One error, whichever function the name is: the pattern stands at a
    -- fresh type, as in 'inferPatternAt' for a 'PatExpr' that is not
    -- comparable, and refers to the first of them.
    refuseFunctions (u, o, t, tk) fns = do
      tys <- traverse (\ (_, o', ty, _) -> (o',) <$> applySubst (withoutForall ty)) fns
      addError (ActionPatternNotComparableNames n tys)
      n' <- setAnnResolvedType t (Just tk) n
      resPat <- setAnnResolvedType t Nothing
        (PatExpr (wrapperAnno ann) (Var (soleHoleAnno ann) (Ref n' u o)))
      patTy <- fresh (NormalName "p")
      pure (resPat, patTy, [])

    -- A reference reads exactly as the explicit @EXACTLY@ form always did.
    -- The two annotations are deliberately different: see
    -- Note [Hole arity of a synthesised reference].
    asReference = inferPatternAt slot (PatExpr (wrapperAnno ann) (Var (soleHoleAnno ann) n))
    asBinder    = inferPatternApp Nothing ann n [] `orElse` inferPatternVar n
inferPatternAt slot g@(PatApp ann n ps)   = errorContext (WhileCheckingPattern g) do
  -- R1, applied form. @MUST `pay invoice` (`fee for` tier)@ — a head that
  -- names something in scope which is NOT a data constructor cannot be a
  -- pattern at all ('resolveConstructor' would refuse it); read the whole
  -- thing as the application it looks like.
  --
  -- Without this the expression reading is unreachable for a parenthesised
  -- application: R2 has the parser try the pattern reading first, and
  -- @(`payment by` Alice 1500)@ IS a well-formed pattern syntactically, so
  -- the parser commits to it and the checker then rejects a head that is not
  -- a constructor. Measured on this corpus: four sites, all of which the
  -- sweep would otherwise break
  -- (doc/concepts/legal-modeling/regulative-layer-whole-example.l4:139 and
  -- jl4/examples/legal/ceo-performance-award.l4:360,364,415).
  --
  -- This turns an error into a meaning, and does not turn one meaning into
  -- another. A juxtaposed bracket is read as the expression is, so a head typed
  -- through a type synonym (@GIVEN f IS A Pricer@, @DECLARE Pricer IS A
  -- FUNCTION FROM NUMBER TO NUMBER@) is applied to what follows it, as it is
  -- in an expression and as @f OF x@ applies it, and is not given as an
  -- argument of what follows it (#1148, fixed in the phrase reader's
  -- @mayBeFunction@).
  pos <- asks (.actionPatternPos)
  reading <- if pos == NotInActionPattern then pure ReadsAsConstructor else actionNameReading n
  -- The 'PatExpr' wrapper gets an annotation of its own; @e@ keeps @ann@,
  -- whose holes match 'App' field for field. Note [Hole arity of a
  -- synthesised reference].
  -- No R5 notice on this path, and the reason is the notice's own text. It
  -- says the name "refers to X rather than introducing a new name of its own",
  -- and offers a placeholder as the alternative — both of which are false of an
  -- APPLIED head, which could never have introduced a name or matched anything
  -- (base refused the same text outright, "I could not find a definition").
  -- Reported by the 2026-09-16 review: 3 of the 26 notices in the goldens were
  -- this class, notices with no hazard behind them.
  case (reading, patternAsExpr (PatApp ann n ps)) of
    (ReadsAsLexicalReference, Just e)  -> inferPatternAt slot (PatExpr (wrapperAnno ann) e)
    (ReadsAsOuterReference, Just e)    -> inferPatternAt slot (PatExpr (wrapperAnno ann) e)
    _                                  -> inferPatternApp slot ann n ps
inferPatternAt slot g@(PatCons ann p1 p2) = errorContext (WhileCheckingPattern g) do
  -- When the pattern fills a slot that holds a list, the head fills a slot of
  -- the list's element type, and R7 refuses a pinned value against that slot
  -- as it does for an argument of its own. The tail fills the list's slot.
  elementSlot <- maybe (pure Nothing) listElementNow slot
  (rp1, rt1, extend1) <- descendActionPattern (inferPatternAt elementSlot p1)
  let listType = list rt1
  (rp2, extend2) <- descendActionPattern (checkPatternAt slot ExpectConsArgument2Context p2 listType)

  -- Allows us to hover over the 'FOLLOWED BY',
  -- giving us a type signature.
  patCons <- setAnnResolvedType listType Nothing (PatCons ann rp1 rp2)
  pure (patCons, listType, extend1 <> extend2)
inferPatternAt slot g@(PatExpr ann expr) = errorContext (WhileCheckingPattern g) do
  -- R3: an @EXACTLY@ written inside a deontic action is now redundant, and
  -- says so. The keyword is read back off the concrete syntax because R2's
  -- bare parenthesised expression produces the very same 'PatExpr'.
  --
  -- The forms that say the keyword cannot be dropped are given before the
  -- check of what is pinned; the form that says nothing is broken is given by
  -- 'checkActionPattern' once the whole action has checked: see
  -- 'warnDeprecatedExactly' and 'warnDropExactly'.
  warnDeprecatedExactly ann expr pinned
  where
    pinned = do
      pos <- asks (.actionPatternPos)
      -- 'leaveActionPattern': below this point we are in an EXPRESSION, which may
      -- contain a @CONSIDER@ whose branch patterns are ordinary patterns (R6).
      (rexpr, ty) <- leaveActionPattern (inferExpr expr)
      -- R7, extended by the 2026-09-16 review: a pinned value is matched by
      -- EQUALITY, and a function has none. Both spellings land here — the
      -- reference R1 synthesised and the @EXACTLY@ an author wrote — so refusing
      -- it once here covers both, and covers it at @l4 check@ rather than at the
      -- first @#TRACE@, where it arrived as "trying to check equality on types
      -- that do not support it" with nothing to say which name was at fault.
      -- Argument position only: at the head a function-typed action already fails
      -- the rule's declared @DEONTIC OF …@ type, and that message is the better
      -- one.
      --
      -- The pattern then stands in the slot at a type of its own, not at the
      -- function's: 'checkPattern' unifies the pattern's type with the slot's, and
      -- a function in a slot that is not a function's would report a second error
      -- for the same mistake. The annotation keeps the function's type, which is
      -- what the name has.
      --
      -- Whether the type is a function's is read as it stands now, after the
      -- substitution so far and through type synonyms: a name defined as a lambda
      -- has a type that is an inference variable until it is solved, and
      -- @DECLARE Pricer IS A FUNCTION FROM NUMBER TO NUMBER@ is a function type
      -- under another name.
      tyNow <- applySubst ty
      pinnedFunction <- if pos == InActionArgument then isFunctionTypeNow tyNow else pure False
      --
      -- The slot's own type is read the same way, for a value whose own type
      -- does not hold a function but still has an unsolved variable in it. A name
      -- defined LOWER in the file than the rule, with no signature, is such a
      -- value, and so is a list or a @MAYBE@ made of one (@LIST bump@, @JUST
      -- bump@): its type has no function in it yet when the action is checked,
      -- so its own type says nothing. But if the slot holds a function where the
      -- unsolved variable stands, so would whatever fits it, and no function can
      -- be compared.
      --
      -- The two types are walked together ('unsolvedStandsWhereSlotHolds'): the
      -- refusal is for a value whose known part fits the slot. A value whose known
      -- part does not, @NOTHING@ in a slot that holds a function, goes to
      -- unification, which reports the type mismatch it is. A value whose type is
      -- fully known is judged by that type: a function, or a type that holds one,
      -- is refused as above, and any other type goes to unification.
      --
      -- So @NOTHING@ in a slot that is a @MAYBE@ of a function, and an empty
      -- @LIST@ in a slot that is a @LIST@ of functions, whose element type is
      -- unsolved, are refused, though they would compare.
      slotType <- traverse applySubst (guard (pos == InActionArgument) *> slot)
      --
      -- A value of a type that holds a function, a @LIST OF@ functions, is not
      -- comparable either: comparing two lists compares their elements.
      pinnedHolds <- if pos == InActionArgument && not pinnedFunction then holdsFunctionNow tyNow else pure False
      -- Beside either of those the value is already refused, and once is enough.
      slotRefuses <- if pinnedFunction || pinnedHolds
        then pure False
        else maybe (pure False) (unsolvedStandsWhereSlotHolds tyNow) slotType
      let notComparable = pinnedFunction || pinnedHolds || slotRefuses
      when (pinnedFunction || pinnedHolds) $ do
        shown <- declaredTypeOf rexpr tyNow
        addError $ (if pinnedFunction then ActionPatternNotComparable else ActionPatternNotComparableHolds) rexpr shown
      forM_ (guard slotRefuses *> slotType) \ st ->
        addError (ActionPatternNotComparableSlot rexpr st)
      resPatExpr <- setAnnResolvedType ty Nothing (PatExpr ann rexpr)
      patTy <- if notComparable then fresh (NormalName "p") else pure ty
      pure (resPatExpr, patTy, [])
inferPatternAt _slot g@(PatLit ann lit) = errorContext (WhileCheckingPattern g) do
  ty <- inferLit lit
  resPatLit <- setAnnResolvedType ty Nothing (PatLit ann lit)
  pure (resPatLit, ty, [])

inferPatternVar :: Name -> Check (Pattern Resolved, Type' Resolved, [CheckInfo])
inferPatternVar n = do
  rn <- def n
  rt <- fresh (NormalName "p")
  let
    patVar =
      PatVar
        (mkAnno [mkHoleWithSrcRange rn])
        rn
  pure (patVar, rt, [makeKnown rn (KnownTerm rt Local)])

-- | The head of a regulative action is a constructor applied to arguments, and
-- the type its slot holds is known ('checkActionPattern'): unify the type the
-- constructor makes with it, before the arguments are read, all or nothing
-- ('unifyOrLeaveAlone'). A variable of the constructor is then what the slot
-- makes of it, as it is for the arguments of a constructor within the pattern
-- ('argumentSlots'), and a name that is refused as a function can be kept as a
-- placeholder where its field's type is that variable.
--
-- Only the head does it, and only where its slot is a type and not a variable
-- that nothing has bound, which is the rule's own action when it is not told its
-- type. A head that does not fit is not unified at all, and its error is the one
-- it was: the check that follows the pattern reports it.
givenToHead :: Maybe (Type' Resolved) -> Type' Resolved -> Int -> Check ()
givenToHead slot t nargs = do
  pos <- asks (.actionPatternPos)
  case (pos, slot, t) of
    (AtActionHead, Just s, Fun _ onts rt) | length onts == nargs -> do
      s' <- walkHead s
      case s' of
        InfVar {} -> pure ()
        _         -> void (unifyOrLeaveAlone s' rt)
    _ -> pure ()

inferPatternApp :: Maybe (Type' Resolved) -> Anno -> Name -> [Pattern Name] -> Check (Pattern Resolved, Type' Resolved, [CheckInfo])
inferPatternApp slot ann n ps = do
  -- We are employing a similar strategy as in the App case for expressions.
  --
  -- 1.
  (rn, pt) <- resolveConstructor n
  t <- instantiate pt
  givenToHead slot t (length ps)

  -- 2. - 5.
  (rps, rt, extend) <- matchPatFunTy slot rn t ps

  ann' <- setAnnResolvedType rt (Just Constructor) ann

  pure (PatApp ann' rn rps, rt, extend)

-- | pattern tree, vaguely adapted from lower your guards
data PatTree' i n
  = PatOr (PatTree' i n) (PatTree' i n)
  -- ^ choice between two pattern trees
  | PatLeaf (Branch n)
  -- ^ select RHS
  | PatAnd (Guard i n) (PatTree' i n)
  -- ^ a constructor name that must be matched
  | PatNoBranches
  deriving stock (Eq, Show, Generic, Functor)

-- | simplified guard type
data Guard i n
  = MkGuard
  { info :: i
  , binding :: n
  , constructor :: n
  , constructorArgs :: [n] }
  | LitGuard n LitKey
  -- ^ the scrutinee is this number or piece of text (a literal pattern, or
  -- @EXACTLY@ of a literal). A constructor guard's info lists the type's
  -- other constructors; a column of numbers or text has no end of other
  -- values, so a literal guard carries none.
  deriving stock (Eq, Show, Generic, Functor)

-- | The identity of a number or a piece of text in a pattern: what the
-- evaluator compares, so @1@ and @1.0@ are one key, and so are @0.10@ and
-- @0.1@. Never compare a 'Lit' itself: its 'Eq' includes the annotation.
data LitKey
  = LitNum Rational
  | LitStr Text
  deriving stock (Eq, Ord, Show, Generic)

-- | A name at its first keyword: the given elements of its annotation that
-- are not keywords, and the keywords in source order, the first visible and
-- the others hidden, with where each of the others is.
data NamedByKeywords = MkNamedByKeywords Name [AnnoElement]

namedByKeywords :: Name -> [AnnoElement] -> [AnnoElement] -> NamedByKeywords
namedByKeywords name keep keywordElems =
  MkNamedByKeywords (MkName anno' (rawName name)) laterKeywords
  where
    ordered = List.sortOn elemStart (nubOrdOn elemStart keywordElems)
    (firstKeywords, laterKeywords) = case ordered of
      k : ks -> ([withVisibility Visible k], map (withVisibility Hidden) ks)
      [] -> ([], [])
    payload' = List.sortOn elemStart (keep <> firstKeywords <> laterKeywords)
    anno0 = set #payload payload' (getAnno name)
    anno' = set #range (rangeOf anno0) anno0
    elemStart = fmap (.start) . elemRange
    elemRange = \ case
      AnnoCsn _ c -> c.payload.range
      AnnoHole r -> r
    withVisibility v = \ case
      AnnoCsn r c -> AnnoCsn r (set (#payload % #visibility) v c)
      el -> el

isVisibleElem :: AnnoElement -> Bool
isVisibleElem = \ case
  AnnoCsn _ c -> isCsnClusterVisible c
  AnnoHole _ -> True

litKey :: Lit -> LitKey
litKey = \ case
  NumericLit _ r -> LitNum r
  StringLit _ t  -> LitStr t

-- | The literal a key stands for, with no tokens. A suggested clause prints
-- the first spelling the clauses give the key instead ('checkClauseMatrix',
-- 'literalAsWritten'); this one prints exactly
-- ('L4.Utils.Ratio.prettyRatioExact'), however many digits it has.
litKeyToLit :: LitKey -> Lit
litKeyToLit = \ case
  LitNum r -> NumericLit emptyAnno r
  LitStr t -> StringLit emptyAnno t

type PatTree = PatTree' Info

desugarBranches :: Expr Resolved -> [Branch Resolved] -> Check (Resolved, PatTree Resolved)
desugarBranches scrut nebs = do
  v <- case scrut of
    Var _ x -> pure x
    _ -> newPatName
  res <- case nebs of
    [] -> pure PatNoBranches
    _ -> flip evalStateT mempty $ foldr1 PatOr <$> traverse (desugarBranch v) nebs
  pure (v, res)
 where
  desugarBranch :: Resolved -> Branch Resolved -> StateT VarEnv Check (PatTree Resolved)
  desugarBranch v  = \ case
    b@(MkBranch _ (When _ p) _) -> do
      foldr PatAnd (PatLeaf b) <$> desugarPat v p
    b@(MkBranch _ (Otherwise {}) _) -> pure (PatLeaf b)

  -- NOTE: if there's no scrutinee, we create a new variable that is then putas the scrutinee.
  -- So: WHEN Foo Bar THEN expr essentially becomes WHEN Foo bar THEN CONSIDER bar WHEN Bar THEN expr

newPatName :: Check Resolved
newPatName = do
  unq <- newUnique
  let rn = NormalName "patvar"
      n = MkName emptyAnno rn
  pure $ Def unq n

-- NOTE: the 'VarEnv' recycles the fresh payload variables allocated for a
-- constructor occurrence, so that the SAME scrutinee position matched
-- against the same constructor in DIFFERENT branches shares variables —
-- 'uncoverRefinement' reasons across branches through that sharing. The
-- map must be keyed by (scrutinized variable, constructor), not by the
-- constructor alone: with constructor-only keying, a second occurrence of
-- the same constructor at a *sibling* position within one branch (e.g.
-- @WHEN W (JUST x) (JUST y)@) would reuse the first position's variables,
-- producing bogus cross-position equalities (false redundancy warnings)
-- and even self-referential constraints (@v = JUST v@) that send
-- 'expandToPattern' into an infinite loop.
--
-- Lifted out of 'desugarBranches' so that the clause-matrix analysis
-- ('checkClauseMatrix') can desugar per (scrutinee, pattern) pair, running
-- ONE 'VarEnv' across all rows and columns of a clause matrix (cross-clause
-- payload-variable sharing is what the nabla reasoning needs; the
-- two-component key keeps columns from colliding).
desugarPat :: Resolved -> Pattern Resolved -> StateT VarEnv Check [Guard Info Resolved]
desugarPat scrut' pat = do
  ei <- lift (asks (.entityInfo))
  case pat of
    PatApp ((.extra.resolvedInfo) -> Just info) c ps ->
      Map.lookup (getUnique scrut', getUnique c) <$> get >>= \ case
        Just existingVars -> do
          pats <- getAp $ flip foldMap (zip existingVars ps) \(var, p) -> Ap do
            desugarPat var p

          pure (MkGuard info scrut' c existingVars : pats)

        Nothing -> do
          (vs, pats) <- getAp $ flip foldMap ps \p -> Ap do
            n <- lift newPatName
            guards <- desugarPat n p
            pure ([n], guards)

          modify' (Map.insert (getUnique scrut', getUnique c) vs)
          pure (MkGuard info scrut' c vs : pats)

    -- NOTE: this second case is very similar to the one for PatApp, because Cons in general is basically a PatApp
    PatCons ((.extra.resolvedInfo) -> Just info) ph pt ->
      Map.lookup (getUnique scrut', consUnique) <$> get >>= \ case
        Just [nh, nt] -> do
          ph' <- desugarPat nh ph
          pt' <- desugarPat nt pt
          pure (MkGuard info scrut' consRef [nh, nt] : ph' <> pt')

        _p -> assert (isNothing _p) do
          nh <- lift newPatName
          nt <- lift newPatName
          ph' <- desugarPat nh ph
          pt' <- desugarPat nt pt
          modify' (Map.insert (getUnique scrut', consUnique) [nh, nt])
          pure (MkGuard info scrut' consRef [nh, nt] : ph' <> pt')

    PatVar _ _ -> pure []
    PatLit _ l -> pure [LitGuard scrut' (litKey l)]
    PatExpr ann e -> case e of
      -- EXACTLY 0 is 0
      Lit _ l -> pure [LitGuard scrut' (litKey l)]
      Var _ r
        -- EXACTLY n, with n the scrutinee itself: the input is compared with
        -- itself, so the pattern matches every input, like the bare name.
        | r `sameResolved` scrut' -> pure []
        -- EXACTLY Red is Red; EXACTLY TRUE is TRUE. The info a constructor
        -- guard needs is on this pattern's own anno, as on a 'PatApp'.
        | Just (_, KnownTerm _ Constructor) <- Map.lookup (getUnique r) ei
        , Just _ <- view annInfo ann
        -> desugarPat scrut' (PatApp ann r [])
      -- Any other EXACTLY compares the input with a value this model cannot
      -- name, so it gets no guard: 'columnVerdict' drops the clause or arm,
      -- or stands the analysis down, before it reaches here.
      _ -> pure []
    -- This wildcard fires only for a PatApp/PatCons whose anno lacks
    -- 'resolvedInfo'. That requires a RANGELESS anno: 'setAnnResolvedType'
    -- routes through 'withRange', which is a silent no-op when the anno has no
    -- 'SrcRange'. The parser always stamps ranges on pattern annos, so this is
    -- unreachable from surface syntax (verified empirically across all
    -- user-writable pattern forms, T4). However, any future stage that
    -- synthesizes CONSIDER branches with 'emptyAnno' would land here — the
    -- root cause would be the missing range, not missing type information.
    -- ('checkClauseMatrix' guards against it with 'patternInfoComplete'.)
    _ -> error "fatal internal error: expected type information but didn't get any"

-- | Recycled payload variables, keyed by (scrutinized variable, constructor).
-- See the NOTE on 'desugarPat' for why both components are required.
type VarEnv = Map (Unique, Unique) [Resolved]

-- | replace 'Info' with the names of the constructors that the type has
concretizeInfo :: Map Unique [n] ->  PatTree n -> PatTree' [n] n
concretizeInfo cmap = \case
 PatOr t1 t2 -> PatOr (concretizeInfo cmap t1) (concretizeInfo cmap t2)
 PatLeaf e -> PatLeaf e
 PatNoBranches -> PatNoBranches
 PatAnd (MkGuard i b n ns) t -> case i of
   TypeInfo ty _
     | TyApp _ r _ <- ty
     , Just cs <- Map.lookup (getUnique r) cmap
     -> PatAnd (MkGuard cs b n ns) (concretizeInfo cmap t)
   _ -> PatAnd (MkGuard [] b n ns) (concretizeInfo cmap t)
 PatAnd (LitGuard b k) t -> PatAnd (LitGuard b k) (concretizeInfo cmap t)

-- a constraint
data Constr n
  = IsEq n n [n]
  -- ^ in that order:
  -- - the expression that is scrutinized (most often a Var)
  -- - the constructor
  -- - the variables that are scrutinized when scrutinizing this constructor's arguments
  | IsNotEq n n [n] [n]
  -- ^ in that order:
  -- - the expression that is scrutinized (most often a Var)
  -- - the constructor
  -- - the variables that are scrutinized when scrutinizing this constructor's arguments
  -- - the other constructors of the type that this constraint is about
  | IsEqLit n LitKey
  -- ^ the scrutinized expression is this number or piece of text
  | IsNotEqLit n LitKey
  -- ^ the scrutinized expression is not this number or piece of text. There
  -- is no list of "the others": a column of numbers or text has no end of
  -- them, which is why only a clause written with the input's name covers
  -- what is left ('expandToPatterns').
  deriving stock (Eq, Ord, Show, Generic, Functor, Foldable)

data Nabla n
 = Bottom
 | Consistent !(Set (Constr n))
 deriving stock (Foldable)

lookupConstraints :: Eq n => n -> Nabla n -> [Constr n]
lookupConstraints n = \ case
  Bottom -> []
  Consistent s -> mapMaybe (\c -> if constraintName c == n then Just c else Nothing) $ Set.toList s

constraintName :: Constr n -> n
constraintName = \ case
  IsEq n _ _ -> n
  IsNotEq n _ _ _ -> n
  IsEqLit n _ -> n
  IsNotEqLit n _ -> n

-- | Add one constraint to a consistent constraint set; 'Nothing' if it
-- contradicts a constraint already present (the refined value space is
-- empty, so the candidate 'Nabla' dies).
--
-- A number or a piece of text is checked by looking its key up, not by
-- reading every constraint on its variable: a table of n keyed arms leaves
-- n constraints on one variable. Reading them all for each arm, together
-- with the key 'analyzeGuardRows' built for its one nabla, made a CONSIDER
-- of 4,000 numbers take 21 s of CPU time to check, against 5.6 s without
-- both. Only a number or a piece of text can contradict one
-- ('isConsistentWith'): its opposite under the same key, or, for an
-- equality, an equality under another key.
addConstraint :: Constr Resolved -> Nabla Resolved -> Maybe (Nabla Resolved)
addConstraint _ Bottom = Nothing
addConstraint c nabla@(Consistent s)
  | c `Set.member` s = Just nabla
  | consistent = Just (Consistent (Set.insert c s))
  | otherwise = Nothing
  where
    consistent = case c of
      IsNotEqLit n k -> not (IsEqLit n k `Set.member` s)
      IsEqLit n k ->
        not (IsNotEqLit n k `Set.member` s) && not (any (pinnedElsewhere n) [Set.lookupLT c s, Set.lookupGT c s])
      _ -> all (c `isConsistentWith`) (lookupConstraints (constraintName c) nabla)
    -- The equalities on one variable sort together, after the tag and the
    -- variable, by key; @c@ is not in the set, so if one is there, it is a
    -- neighbour of where @c@ would go.
    pinnedElsewhere n = \ case
      Just (IsEqLit n' _) -> n' == n
      _ -> False

isConsistentWith :: Constr Resolved -> Constr Resolved -> Bool
IsEq n1 c1 _ `isConsistentWith` IsEq n2 c2 _ | n1 `sameResolved` n2 = c1 `sameResolved` c2
IsNotEq n1 c1 _ _ `isConsistentWith` IsEq n2 c2 _ | n1 `sameResolved` n2 = not $ c1 `sameResolved` c2
IsEq n1 c1 _ `isConsistentWith` IsNotEq n2 c2 _ _ | n1 `sameResolved` n2 = not $ c1 `sameResolved` c2
-- a literal's identity is its key: 1 and 1.0 are the same number
IsEqLit n1 k1 `isConsistentWith` IsEqLit n2 k2 | n1 `sameResolved` n2 = k1 == k2
IsNotEqLit n1 k1 `isConsistentWith` IsEqLit n2 k2 | n1 `sameResolved` n2 = k1 /= k2
IsEqLit n1 k1 `isConsistentWith` IsNotEqLit n2 k2 | n1 `sameResolved` n2 = k1 /= k2
_ `isConsistentWith` _ = True

-- | Give up the whole analysis when the uncovered set exceeds this many
-- alternatives. The uncovered set grows by at most (guards per branch) per
-- branch before consistency pruning, so realistic matches stay tiny; only
-- pathological shapes (dozens of many-field record arms) approach this, and
-- for them "no warning" beats hanging the checker — and the IDE with it.
maxUncoveredNablas :: Int
maxUncoveredNablas = 128

-- | Stop enumerating missing-branch SUGGESTIONS beyond this many. One
-- uncovered alternative can still denote a cartesian product of
-- constructor choices across independent positions; past this bound we
-- suppress the missing-branch warning (the redundancy results stay) rather
-- than print pages of arms.
maxMissingSuggestions :: Int
maxMissingSuggestions = 64

-- | How many missing branches a CONSIDER written by hand lists when it has
-- more than 'maxMissingSuggestions' to list and no second tier to fall back
-- to (no branch with a number or a piece of text, written out or as the
-- value of an @EXACTLY@): the first of them, and no more, so that the warning
-- is partial where it would otherwise be absent, and says so, and a gap of any
-- size is listed at the cost of this many rows. A rule written as clauses lists
-- none past 'maxMissingSuggestions' (see 'literalTiers').
maxOverflowSuggestions :: Int
maxOverflowSuggestions = 128

-- | The three caps, unless @--max-memory@ sets others.
usualListCaps :: ListCaps
usualListCaps = MkListCaps
  { uncoveredSets = maxUncoveredNablas
  , missingListed = maxMissingSuggestions
  , firstListed   = maxOverflowSuggestions
  }

-- | Sequential coverage analysis, one branch at a time — the classic
-- residual-set ("Lower Your Guards") shape:
--
--   * @uncovered@ is a DISJUNCTION of consistent constraint sets
--     ('Nabla's) describing every value not matched by the branches seen so
--     far; it starts as the unconstrained set (everything).
--   * A branch whose guard conjunction is inconsistent with EVERY current
--     'Nabla' covers nothing new: redundant. That holds of a branch with no
--     guards (an OTHERWISE, a bare binder, an @EXACTLY@ of the scrutinee
--     itself) too: it is consistent with every 'Nabla', so it is redundant
--     when there is none, which is when an earlier branch with no guards has
--     taken the whole value space (its residue is empty). After branches
--     that merely name every constructor the 'Nabla's stay, each with every
--     constructor excluded, so a defensive trailing catch-all there is not
--     flagged. That is deliberate: the refinement-tree analysis this
--     replaced did not flag it either.
--   * Splitting a 'Nabla' against a branch with guards @g1..gk@ yields the
--     standard residue: @nabla ∧ ¬g1@, @nabla ∧ g1 ∧ ¬g2@, …; inconsistent
--     conjunctions die immediately.
--
-- Keeping the disjunction as an explicit SET of independent nablas (instead
-- of one refinement TREE walked per query, or one unioned constraint set)
-- is what makes this both correct and fast: the predecessor tree walk was
-- exponential in the branch count for multi-guard arms — a total, idiomatic
-- 16-branch match over a record of four MAYBEs hung the checker — and the
-- unioned-set variant conflated independent disjuncts, silently
-- under-reporting missing arms. Each nabla is expanded to suggestions
-- separately.
--
--
-- Shared by the clauses of a multi-clause group and a CONSIDER, through
-- 'literalTiers'. Returns the uncovered nablas and the redundant branches
-- (in source order); 'Nothing' when the 'maxUncoveredNablas' cap trips —
-- bail to no-warning: fail-open (no warning is better than a wrong one or a
-- hang).
analyzeGuardRows
  :: Int
  -- ^ the most uncovered nablas
  -> [([Guard [Resolved] Resolved], Branch Resolved)]
  -> Maybe ([Nabla Resolved], [Branch Resolved])
analyzeGuardRows most branches = do
  (uncovered, redundant) <- foldM analyzeBranch ([Consistent Set.empty], []) branches
  pure (uncovered, reverse redundant)
  where
    analyzeBranch (uncovered, redundant) (guards, b) =
      let coversSomething =
            any (\nab -> isJust (foldM (flip addConstraint) nab (map guardEq guards))) uncovered
          redundant'
            | not coversSomething = b : redundant
            | otherwise = redundant
          uncovered' =
            nubNablas (concatMap (splitByGuards guards) uncovered)
      in if length (take (most + 1) uncovered') > most
           then Nothing
           else Just (uncovered', redundant')

    -- the residue of one nabla against one branch's guard conjunction
    splitByGuards guards nabla = go nabla guards
      where
        go _ [] = []
        go nab (g : gs) =
          maybeToList (addConstraint (guardNeq g) nab)
          <> case addConstraint (guardEq g) nab of
               Nothing   -> [] -- prefix already impossible: no deeper residue
               Just nab' -> go nab' gs

    guardEq  (MkGuard _cs b n ns) = IsEq b n ns
    guardEq  (LitGuard b k)       = IsEqLit b k
    guardNeq (MkGuard cs b n ns)  = IsNotEq b n ns cs
    guardNeq (LitGuard b k)       = IsNotEqLit b k

    -- One nabla is left alone: its key copies every constraint in it, and
    -- a table of keyed arms leaves one nabla with a constraint per arm.
    nubNablas = \ case
      ns@[_] -> ns
      ns     -> nubOrdOn nablaKey ns

    nablaKey = \ case
      Bottom       -> Nothing
      Consistent s -> Just (Set.map (fmap getUnique) s)

-- | Decompose the desugared pattern tree back into its per-branch guard
-- chains. 'desugarBranches' only ever builds a right-nested 'PatOr' of
-- @foldr PatAnd (PatLeaf b)@ chains, but stay total: any other shape means
-- the analysis quietly stands down ('Nothing').
flattenPatTree :: PatTree' i n -> Maybe [([Guard i n], Branch n)]
flattenPatTree = \ case
  PatOr t1 t2   -> (<>) <$> flattenPatTree t1 <*> flattenPatTree t2
  PatNoBranches -> Just []
  t             -> (: []) <$> chain [] t
  where
    chain acc = \ case
      PatAnd g t -> chain (g : acc) t
      PatLeaf b  -> Just (reverse acc, b)
      _          -> Nothing

-- | What a consistent 'Nabla' says about ONE variable: pinned to a
-- constructor ('EqCon'), excluded from some constructors ('NotEqCons'
-- carrying the remaining candidates), pinned to a number or a piece of text
-- ('EqLit'), or unconstrained ('NoInfo'). Excluded from some numbers or
-- texts is 'NoInfo' too: the remaining candidates cannot be listed, and the
-- wildcard that stands for them is right, if wide.
data ConsistentSet n
  = EqCon n [n]
  | NotEqCons [n] [n]
  | EqLit LitKey
  | NoInfo

expandToPattern :: (Resolved -> Int) -> Resolved -> Nabla Resolved -> [BranchLhs Resolved]
expandToPattern ctorArity scrut nabla =
  map patternToBranch (expandToPatterns ctorArity scrut nabla)
 where
  patternToBranch pat
    | PatVar _ var <- pat, var `sameResolved` underscoreRef
    = Otherwise emptyAnno
    | otherwise = When emptyAnno pat

-- | The pattern-level half of 'expandToPattern' (without the
-- OTHERWISE-wrapping), shared with the clause-matrix path
-- ('checkClauseMatrix'), which expands one uncovered nabla PER COLUMN
-- scrutinee and takes the cartesian product across columns. A column about
-- which the nabla has no information comes back as
-- @'PatVar' _ 'underscoreRef'@; the caller decides how to render it.
expandToPatterns :: (Resolved -> Int) -> Resolved -> Nabla Resolved -> [Pattern Resolved]
expandToPatterns ctorArity scrut = \ case
  Bottom -> []
  n@Consistent {} -> go Set.empty scrut n
 where
  -- An 'IsEq' PINS the variable: it dominates and subsumes any
  -- accompanying 'IsNotEq' constraints (a consistent set can hold e.g.
  -- {x = C1, x /= C2}; the inequality carries no extra information once
  -- the equality is known — treating it as an alternative used to append
  -- spurious wildcard/other-constructor suggestions).
  toConsistentSet :: [Constr Resolved] -> ConsistentSet Resolved
  toConsistentSet cs' = case [ (c, ns) | IsEq _ c ns <- cs' ] of
    (c, ns) : _ -> EqCon c ns
    []          -> case [ k | IsEqLit _ k <- cs' ] of
      k : _ -> EqLit k
      []    -> goNeq cs'
    where
      goNeq [] = NoInfo
      goNeq (IsNotEq _ c ns cs : rest) = case goNeq rest of
        NotEqCons _ ncs -> NotEqCons ns (delByUnq c ncs)
        NoInfo          -> NotEqCons ns (delByUnq c cs)
        e@EqCon {}      -> e
        e@EqLit {}      -> e
      goNeq (IsEq {} : rest) = goNeq rest
      goNeq (IsEqLit {} : rest) = goNeq rest
      goNeq (IsNotEqLit {} : rest) = goNeq rest

  delByUnq = deleteBy sameResolved

  -- INVARIANT: a variable can never legitimately occur in its own payload —
  -- 'desugarPat' allocates fresh payload variables per (scrutinee, ctor)
  -- position. The @seen@ set is an occurs-check backstop: should a future
  -- constraint-generation bug ever produce a self-referential 'IsEq' again
  -- (as the constructor-only 'VarEnv' keying once did), the expansion
  -- degrades that position to @_@ instead of diverging (which would hang
  -- the type-checker, and with it the IDE, on every keystroke).
  go :: Set Unique -> Resolved -> Nabla Resolved -> [Pattern Resolved]
  go seen scrutVar nabla
    | getUnique scrutVar `Set.member` seen = [PatVar emptyAnno underscoreRef]
    | otherwise = go' cnstrs
   where
    seen' = Set.insert (getUnique scrutVar) seen
    cnstrs = toConsistentSet $ lookupConstraints scrutVar nabla
    go' = \ case
      EqCon c ns -> map (mkSuggestedPattern c) (traverse (\n' -> go seen' n' nabla) ns)
      -- pad each suggested constructor with one underscore wildcard per
      -- argument position, so the rendered missing branch is valid L4 the
      -- user can paste (a bare non-nullary constructor would not be)
      NotEqCons _ns ncs -> map (\n' -> mkSuggestedPattern n' (replicate (ctorArity n') (PatVar emptyAnno underscoreRef))) ncs
      EqLit k -> [PatLit emptyAnno (litKeyToLit k)]
      NoInfo -> [PatVar emptyAnno underscoreRef]

  -- The builtin cons constructor must be suggested in its surface form,
  -- a 'PatCons' (rendered @… FOLLOWED BY …@) — never as an application of
  -- the internal cons name. Its arity is intrinsically 2 (and NOT derivable
  -- via 'constructorArity', since @cons@ is tagged 'Computable', not
  -- 'Constructor'), hence the underscore fallback when the argument
  -- patterns were not supplied.
  mkSuggestedPattern :: Resolved -> [Pattern Resolved] -> Pattern Resolved
  mkSuggestedPattern c args
    | getUnique c == consUnique = case args of
        [ph, pt'] -> PatCons emptyAnno ph pt'
        _         -> PatCons emptyAnno wild wild
    | otherwise = PatApp emptyAnno c args
    where wild = PatVar emptyAnno underscoreRef

sameResolved :: Resolved -> Resolved -> Bool
sameResolved = (==) `on` getUnique

inferLit :: Lit -> Check (Type' Resolved)
inferLit (NumericLit _ _) =
  pure number
inferLit (StringLit _ _) =
  pure string

-- | A special case of unification where we know the given type must
-- be a function and we know its arguments. We special-case it because
-- this allows us to generate substantially better error messages.
--
-- NOTE that if there are *no* arguments, we are not expecting a function,
-- and are trivially done.
--
-- | For the arity error of a call by position: the names of the callee's inputs
-- that carry a @TYPICALLY@ default, and of those that do not, when the call
-- gives fewer inputs than the callee takes, every input is named and at least
-- one has a default; otherwise both are empty and the error says nothing more.
defaultedInputNames :: Resolved -> [OptionallyNamedType Resolved] -> Int -> Check ([Text], [Text])
defaultedInputNames callee onts nargs
  | nargs >= length onts = pure ([], [])
  | length named /= length onts = pure ([], [])
  | otherwise = do
      defaults <- asks (Map.findWithDefault Map.empty (getUnique callee) . (.visibleInputDefaults))
      let (hasOne, hasNone) = List.partition (\ n -> Map.member (getUnique n) defaults) named
      pure $ if null hasOne then ([], []) else (map prettyLayout hasOne, map prettyLayout hasNone)
  where
    named = [ n | MkOptionallyNamedType _ (Just n) _ <- onts ]

-- The first argument gives the context each argument is checked in, by its
-- 1-based position.
--
matchFunTy :: (Int -> ExpectationContext) -> Resolved -> Type' Resolved -> [Expr Name] -> Check ([Expr Resolved], Type' Resolved)
matchFunTy _argContext _r t []   =
  pure ([], t)
matchFunTy  argContext r t0 args =
  -- The fuel bounds the synonym-expansion chain so that a cyclic type
  -- synonym (which evades declaration-time detection when it arrives via
  -- imports) cannot make us loop; when it runs out, we report the current
  -- type as non-applicable. Substitution-chase steps do NOT consume fuel:
  -- the substitution is acyclic (see 'bind' in L4.TypeCheck.Unify), so
  -- chasing terminates on its own, and long chains arise from legitimate
  -- alias definitions.
  go synonymExpansionFuel t0
  where
    go :: Int -> Type' Resolved -> Check ([Expr Resolved], Type' Resolved)
    go fuel t
      | fuel <= 0 = illegalAppError t
      | otherwise =
        case t of
          InfVar _ann _pre i -> do
            subst <- use #substitution
            case Map.lookup i subst of
              Nothing -> do
                -- We know nothing about the type of the thing we're applying.
                -- So we construct a new function type of the right shape by
                -- generating variables and bind the variable to that type.
                --
                -- Then we can proceed to checking the arguments.
                argts <- traverse (const (fresh (NormalName "arg"))) args
                rt <- fresh (NormalName "res")
                let tf = fun_ argts rt
                bindInfVar i tf

                rargs <- traverse (\ (j, e, t') -> checkExpr (argContext j) e t') (zip3 [1 ..] args argts)
                pure (rargs, rt)

              Just t' -> go fuel t'
          Fun _ann onts rt
            -- We know already that the type of the thing we're applying
            -- is a function, good. So we can check the number of arguments
            -- and then check the arguments against their expected result
            -- types.
            | nonts == nargs -> do
              rargs <- traverse (\ (j, e, t') -> checkExpr (argContext j) e t') (zip3 [1 ..] args (optionallyNamedTypeType <$> onts))
              pure (rargs, rt)

            | otherwise -> do
              (withDefault, others) <- defaultedInputNames r onts nargs
              addError (IncorrectArgsNumberApp r nonts nargs withDefault others)
              rargs <- fst . unzip <$> traverse inferExpr args
              pure (rargs, rt)
            where
              nonts = length onts
              nargs = length args
          TyApp _ann n ts -> do
            mt' <- tryExpandTypeSynonym n ts
            maybe (illegalAppError t) (go (fuel - 1)) mt'
          _ -> illegalAppError t
    illegalAppError t = do
      -- We are trying to apply a non-function.
      addError (IllegalApp r t (length args))
      rargs <- fst . unzip <$> traverse inferExpr args
      pure (rargs, t)

-- | A variant of matchFunTy for expressions. The main difference is that patterns introduce
-- names, and we need to collect these. With a little bit of work, we could probably unify
-- this with matchFunTy.
--
matchPatFunTy :: Maybe (Type' Resolved) -> Resolved -> Type' Resolved -> [Pattern Name] -> Check ([Pattern Resolved], Type' Resolved, [CheckInfo])
matchPatFunTy _slot _r t []   =
  pure ([], t, [])
matchPatFunTy  slot r t args =
  case t of
    InfVar _ann _pre i -> do
      subst <- use #substitution
      case Map.lookup i subst of
        Nothing -> do
          -- We know nothing about the type of the thing we're applying.
          -- So we construct a new function type of the right shape by
          -- generating variables and bind the variable to that type.
          --
          -- Then we can proceed to checking the arguments.
          argts <- traverse (const (fresh (NormalName "arg"))) args
          rt <- fresh (NormalName "res")
          let tf = fun_ argts rt
          bindInfVar i tf

          (rargs, extends) <- unzip <$> traverse (\ (j, e, t') -> descendActionPattern (checkPattern (ExpectAppArgContext False r j) e t')) (zip3 [1 ..] args argts)
          pure (rargs, rt, concat extends)

        Just t' -> matchPatFunTy slot r t' args
    Fun _ann onts rt
      -- We know already that the type of the thing we're applying
      -- is a function, good. So we can check the number of arguments
      -- and then check the arguments against their expected result
      -- types.
      | nonts == nargs -> do
        let argts = optionallyNamedTypeType <$> onts
        argSlots <- argumentSlots slot rt argts
        (rargs, extends) <- unzip <$> traverse (\ (j, e, t', s') -> descendActionPattern (checkPatternAt (Just s') (ExpectAppArgContext False r j) e t')) (List.zip4 [1 ..] args argts argSlots)
        pure (rargs, rt, concat extends)

      | otherwise -> do
        addError (IncorrectArgsNumberApp r nonts nargs [] [])
        (rargs, _, extends) <- unzip3 <$> traverse (descendActionPattern . inferPattern) args
        pure (rargs, rt, concat extends)
      where
        nonts = length onts
        nargs = length args
    _ -> do
      -- We are trying to apply a non-function.
      addError (IllegalApp r t (length args))
      (rargs, _, extends) <- unzip3 <$> traverse (descendActionPattern . inferPattern) args
      pure (rargs, t, concat extends)

-- | The slot each argument of a constructor pattern fills, for R7. An argument
-- keeps its own type as its slot, except that a variable of the constructor's
-- that appears in its result type, wherever it stands in the argument's type, is
-- replaced by the component of the slot it stands for, when the application
-- fills a slot of the same type constructor. In a slot @MAYBE OF FUNCTION FROM
-- NUMBER TO NUMBER@, the argument of @JUST@ fills a slot that holds a function;
-- in a slot @Box OF FUNCTION FROM NUMBER TO NUMBER@, where a @Box@ has a field
-- @LIST OF a@, the field fills a slot that is a @LIST@ of functions.
--
-- Only a regulative action reads a slot, so a constructor pattern anywhere else
-- keeps its argument types as they are.
argumentSlots :: Maybe (Type' Resolved) -> Type' Resolved -> [Type' Resolved] -> Check [Type' Resolved]
argumentSlots Nothing _ argts = pure argts
argumentSlots (Just slot) result argts = do
  inAction <- inActionPattern
  if not inAction then pure argts else do
    slotNow <- expandHeadNow slot
    resultNow <- applySubst result
    let components = shapeComponents resultNow slotNow
    for argts \ t -> replaceVariables components <$> applySubst t
  where
    shapeComponents :: Type' Resolved -> Type' Resolved -> [(Int, Type' Resolved)]
    shapeComponents (InfVar _ _ i) c = [(i, c)]
    shapeComponents (TyApp _ n ts) (TyApp _ m cs)
      | getUnique n == getUnique m, length ts == length cs = concat (zipWith shapeComponents ts cs)
    shapeComponents _ _ = []

    replaceVariables :: [(Int, Type' Resolved)] -> Type' Resolved -> Type' Resolved
    replaceVariables cs = go
      where
        go = \ case
          InfVar a r i  -> fromMaybe (InfVar a r i) (lookup i cs)
          TyApp a n ts  -> TyApp a n (go <$> ts)
          Fun a onts r  -> Fun a [MkOptionallyNamedType oa mname (go t) | MkOptionallyNamedType oa mname t <- onts] (go r)
          Forall a ns t -> Forall a ns (go t)
          t@Type {}     -> t

-- | A type after the substitution so far, with a type synonym at its head
-- expanded.
expandHeadNow :: Type' Resolved -> Check (Type' Resolved)
expandHeadNow = go synonymExpansionFuel
  where
    go :: Int -> Type' Resolved -> Check (Type' Resolved)
    go fuel ty = do
      ty' <- applySubst ty
      case ty' of
        TyApp _ n ts
          | fuel > 0 -> tryExpandTypeSynonym n ts >>= maybe (pure ty') (go (fuel - 1))
        _ -> pure ty'

-- ----------------------------------------------------------------------------
-- Forward References high level helpers
-- ----------------------------------------------------------------------------

-- | The guard against a type synonym that refers to itself.
--
-- A recursive synonym has no finite expansion, so it would send the
-- synonym-expanding loops of "L4.TypeCheck.Unify" into infinite regress. The
-- fuel there bounds the depth of that regress, not its work: two synonyms that
-- each name themselves twice, unified with each other, ran past 4 GiB. So a
-- synonym in a cycle is given no body at all, and reported as
-- 'CyclicTypeSynonyms'.
--
-- This reads the references themselves, once every body is resolved. A body
-- names the 'Unique' of the synonym each type application in it resolved to,
-- whatever it was spelled (an alias, a section-qualified name, a name two
-- sections both declare), and a name that did not resolve (an ambiguity, an
-- unknown name) names none. A cycle among those is a cycle of expansions.
-- It cannot reject a program the checker accepts correctly: a reference
-- cycle among synonyms has no finite expansion.
--
-- It replaced a pass over spellings, run before anything was resolved,
-- which was both too narrow (it could not see through a qualified name) and
-- too wide: it keyed synonyms by name, so a record, an import, or a synonym
-- of the same name and another arity was taken for the synonym itself and
-- valid programs were rejected.
quarantineResolvedSynonymCycles :: [DeclChecked DeclareOrAssume] -> Check [DeclChecked DeclareOrAssume]
quarantineResolvedSynonymCycles decls = do
  for_ cycles \ cyc -> case cyc of
    []                       -> pure ()
    (_, firstName, _) : _ ->
      errorContext (WhileCheckingDeclare firstName) $
        addError (CyclicTypeSynonyms [ n | (_, n, _) <- cyc ])
  pure (map quarantine decls)
  where
    -- Every synonym that still has a body, in declaration order: the unique
    -- all its spellings share, its declared name, and the uniques its body
    -- applies.
    synonyms :: [(Unique, Name, [Unique])]
    synonyms =
      [ (getUnique r, getOriginal r, map getUnique (typeHeads body))
      | MkDeclChecked _ cis <- decls
      , MkCheckInfo (r : _) (KnownType _ _ (Just body)) _ <- cis
      ]

    -- Each cycle's members in declaration order, the cycles in the order of
    -- their first members.
    cycles :: [[(Unique, Name, [Unique])]]
    cycles =
      map (map snd)
        . List.sortOn (map fst)
        $ [ List.sortOn fst members
          | CyclicSCC members <- stronglyConnComp [ (ix, u, deps) | ix@(_, (u, _, deps)) <- indexed ]
          ]

    indexed :: [(Int, (Unique, Name, [Unique]))]
    indexed = zip [0 ..] synonyms

    quarantine :: DeclChecked DeclareOrAssume -> DeclChecked DeclareOrAssume
    quarantine d = d { publicNames = map unbody d.publicNames }

    unbody :: CheckInfo -> CheckInfo
    unbody ci = case ci of
      MkCheckInfo (r : _) (KnownType k ps (Just _)) _
        | getUnique r `Set.member` cyclic -> ci { checkEntity = KnownType k ps Nothing }
      _ -> ci

    cyclic :: Set Unique
    cyclic = Set.fromList [ u | cyc <- cycles, (u, _, _) <- cyc ]

scanDeclares ::
  (a -> Check [DeclTypeSig]) ->
  (a -> Check [DeclChecked DeclareOrAssume]) ->
  a ->
  Check [DeclChecked DeclareOrAssume]
scanDeclares preScanDecl scanDecl a = do
  rdeclareTypeSigs <- preScanDecl a
  withDeclareTypeSigs rdeclareTypeSigs do
    scanDecl a

withScanTypeAndSigEnvironment ::
  (a -> Check [DeclTypeSig]) ->
  (a -> Check [DeclChecked DeclareOrAssume]) ->
  (a -> Check [FunTypeSig]) ->
  a ->
  ([FunTypeSig] -> Check b) ->
  Check b
withScanTypeAndSigEnvironment preScanDecls scanDecl scanTySig a act = do
  rdeclares <- scanDeclares preScanDecls scanDecl a
  withDeclares rdeclares do
    rdecides <- scanTySig a
    -- A rule declared in a WHERE or a LET is local, and named bare in
    -- @presumed@: it has no section of its own to name it by.
    withDecides Map.empty rdecides $ do
      act rdecides

-- | @'withQualified' rs ce@ takes a list of 'Resolved' names and creates
-- a 'CheckInfo' of @rs@ pointing to the @ce@ 'CheckInfo'.
-- Additionally, we generate qualified names for each @rs@ based on the
-- current stack of 'Section Name's in which the idenfier is defined.
--
-- For example, if we define a function like this:
--
-- @
--   § `Section A` AKA a
--   DEFINE foo ...
-- @
--
-- then @foo@ is defined within the section @`Section A`@ aka @a@.
-- This function would then generate the following names:
--
-- @
-- ["foo", "`Section A`.foo", "a.foo"]
-- @
--
-- All of these can be used to refer to @foo@.
--
-- This function does two independent things, and callers care about the
-- difference (see 'addQualifiedAliases'):
--
-- 1. it records each name's defining section path, which is what makes
--    UNQUALIFIED references to it obey nearest-enclosing-section resolution
--    ('selectByProximity'); and
-- 2. it adds the qualified spellings, which is what makes QUALIFIED references
--    to it resolve at all.
withQualified :: [Resolved] -> CheckEntity -> Check CheckInfo
withQualified rs ce = do
  sects <- asks (.sectionStack)
  -- Remember the section path of each definition so that unqualified references
  -- can later be resolved to the nearest enclosing section. Qualified-name
  -- variants share the same 'Unique' as the original, so recording the original
  -- 'Unique's suffices. (A no-op at top level, where 'sects' is empty.)
  recordSectionPath sects (getUnique <$> rs)
  qualRs <- qualifiedAliases rs
  pure $ makeKnownMany (rs <> qualRs) ce

-- | The section-qualified alias 'Resolved's of the given names, under the
-- current section stack. Empty at top level, and empty for names that are
-- already qualified or are predefined.
--
-- Each alias is a 'defAka' sharing the original's 'Unique', hence its
-- 'CheckEntity' and its source range: it is the same entity under a second
-- spelling, keyed in the environment under a 'QualifiedName' 'RawName' that no
-- 'NormalName' lookup can ever reach.
qualifiedAliases :: [Resolved] -> Check [Resolved]
qualifiedAliases rs = do
  sects <- asks (.sectionStack)
  case nonEmpty sects of
    Nothing -> pure []
    Just (neSects :: NonEmpty (NonEmpty Text)) -> do
      let
        go :: Resolved -> Check [Resolved]
        go r = do
          let
            n = getName r
          case rawName n of
            NormalName t -> do
              let
                newNames =
                  [ MkName (getAnno n) (QualifiedName qual t)
                  | qual <- toList $ sequence neSects
                  ]
              -- Use defAka to share the same Unique as the original entity
              -- This ensures the evaluator can find the entity via qualified name
              traverse (defAka r) newNames
            PreDef _ -> pure []
            QualifiedName _ _ -> pure []

      Extra.concatMapM go rs

-- | Add the section-qualified spellings of every name an already-built
-- 'CheckInfo' binds, and NOTHING else.
--
-- Deliberately not 'withQualified': that would additionally 'recordSectionPath'
-- for the names, which is a change to how UNQUALIFIED references to them
-- resolve, not merely a second way to spell them. Whether data constructors and
-- record selectors should be ranked by section proximity the way values are is
-- a real question — today they are not, and answering it is a separate change
-- with its own spec and its own corpus fallout. #921 is only about giving them
-- a qualified spelling, so this adds a qualified spelling and leaves
-- 'sectionPaths' bit-for-bit as it was.
--
-- (Concretely: with the paths recorded, a constructor @yes@ declared in
-- @§ Alpha@ stops being an ancestor of an unrelated @§ Gamma@, so a reference
-- to @yes@ from @§ Gamma@ that used to pick the constructor becomes ambiguous
-- against a same-typed value @yes@ in @§ Beta@ — and, in the other direction, a
-- previously-ambiguous pair silently resolves to the top-level one. Neither
-- belongs in a fix about spelling.)
addQualifiedAliases :: CheckInfo -> Check CheckInfo
addQualifiedAliases ci = do
  qualRs <- qualifiedAliases ci.names
  pure $ makeKnownMany (ci.names <> qualRs) ci.checkEntity

-- ----------------------------------------------------------------------------
-- Phase 1: Scan & Check Type Declarations (DECLARE & ASSUME)
-- ----------------------------------------------------------------------------

inferTyDeclModule :: Module Name -> Check [DeclChecked DeclareOrAssume]
inferTyDeclModule (MkModule _ _ sects) =
  inferTyDeclSection sects

inferTyDeclSection :: Section Name -> Check [DeclChecked DeclareOrAssume]
inferTyDeclSection (MkSection _ name maka _ topDecls) =
  -- Keep the section stack accurate while inferring type-declaration bodies so
  -- that type references resolve with the correct nearest-enclosing-section
  -- preference.
  withSectionStack name maka $ concat <$> traverse inferTyDeclTopLevel topDecls

inferTyDeclLocalDecl :: LocalDecl Name -> Check (Maybe (DeclChecked DeclareOrAssume))
inferTyDeclLocalDecl = \ case
  LocalDecide _ _ -> pure Nothing
  LocalAssume _ p -> ((Right <$>) <$>) <$> inferTyDeclAssume p

inferTyDeclTopLevel :: TopDecl Name -> Check [DeclChecked DeclareOrAssume]
inferTyDeclTopLevel = \ case
  Declare   _ p -> maybeToList <$> ((Left <$>) <$>) <$> inferTyDeclDeclare p
  Decide    _ _ -> pure []
  Assume    _ p -> maybeToList <$> ((Right <$>) <$>) <$> inferTyDeclAssume p
  Directive _ _ -> pure []
  Import    _ _ -> pure []
  Section   _ s -> inferTyDeclSection s
  Timezone  _ _ -> pure []

inferTyDeclDeclare :: Declare Name -> Check (Maybe (DeclChecked (Declare Resolved)))
inferTyDeclDeclare (MkDeclare ann _tysig appForm t) = prune $
  errorContext (WhileCheckingDeclare (getName appForm)) do
    lookupDeclTypeSigByAnno ann >>= \ declHead -> do
        extendKnownMany declHead.tyVars do
          -- The section-qualified aliases must be regenerated here, not merely
          -- inherited from 'scanTyDeclDeclare'. The scan-phase 'CheckInfo' (with
          -- its qualified variants) is published only by 'withDeclareTypeSigs',
          -- whose scope ends when the declare phase does; what survives into
          -- 'inferProgram' is *this* 'CheckInfo', via 'withDeclares'. Without the
          -- requalification a DECLARE'd type inside a section could not be named
          -- as @`Section`.Type@ from anywhere outside the declare phase (#921).
          -- We requalify the infer-phase entity rather than reuse
          -- @declHead.name@ because only the former carries a type synonym's
          -- expanded body (see 'inferTypeNameAndSynonym').
          --
          -- Aliases only ('addQualifiedAliases', not 'withQualified'): the type
          -- name's section path was already recorded by 'scanTyDeclDeclare',
          -- over the same 'Resolved's under the same section stack, so
          -- re-recording it would be a no-op at best — and we want a guarantee,
          -- not a coincidence, that this fix leaves resolution alone.
          extendTySynonym <- addQualifiedAliases =<< inferTypeNameAndSynonym declHead.rappForm declHead.typeSynonym
          (rt, extendsTyDecl) <- inferTypeDecl declHead.rappForm t
          -- See Note [Adding type information to all binders]
          -- TODO: if we did this later during typecheck, we would be
          -- able to forward reference functions.
          declare <- MkDeclare ann
            <$> traverse resolvedType declHead.rtysig
            <*> traverse resolvedType declHead.rappForm
            <*> pure rt
            >>= nlgDeclare

          pure $ Just MkDeclChecked
            { payload = declare
            , publicNames = extendTySynonym : extendsTyDecl
            }

inferTyDeclAssume :: Assume Name -> Check (Maybe (DeclChecked (Assume Resolved)))
inferTyDeclAssume (MkAssume ann _tysig appForm (Just (Type tann)) mTypically) =
  -- declaration of a type
  errorContext (WhileCheckingAssume (getName appForm)) do
    -- TYPICALLY defaults are meaningless on a TYPE assumption.
    for_ mTypically $ \_ -> addError (TypicallyOnTypeVariable (getName appForm))
    lookupDeclTypeSigByAnno ann >>= \ declHead -> do
        assume <- extendKnownMany (declHead.name:declHead.tyVars) do
          traverse resolvedType (MkAssume ann declHead.rtysig declHead.rappForm (Just (Type tann)) Nothing)
            >>= nlgAssume
        pure $ Just $ MkDeclChecked
          { payload = assume
          , publicNames = [declHead.name]
          }
inferTyDeclAssume (MkAssume _   _      _        _ _) = pure Nothing

scanTyDeclModule :: Module Name -> Check [DeclTypeSig]
scanTyDeclModule (MkModule _ _ sects) =
  scanTyDeclSection sects

scanTyDeclSection :: Section Name -> Check [DeclTypeSig]
scanTyDeclSection (MkSection _ name maka _ topDecls) =
  -- NOTE: previously this phase did NOT push the section, so DECLARE/type-ASSUME
  -- names defined inside sections received neither qualified-name variants nor a
  -- recorded section path (unlike DECIDE/term-ASSUME, handled in
  -- 'scanFunSigSection'). Pushing here fixes that asymmetry so that types and
  -- terms scope identically.
  withSectionStack name maka $ concat <$> traverse scanTyDeclTopLevel topDecls

scanTyDeclTopLevel :: TopDecl Name -> Check [DeclTypeSig]
scanTyDeclTopLevel = \ case
  Declare   _ p -> List.singleton <$> scanTyDeclDeclare p
  Decide    _ _ -> pure []
  Assume    _ p -> maybeToList <$> scanTyDeclAssume p
  Directive _ _ -> pure []
  Import    _ _ -> pure []
  Section   _ s -> scanTyDeclSection s
  Timezone  _ _ -> pure []

scanTyDeclLocalDecl :: LocalDecl Name -> Check (Maybe DeclTypeSig)
scanTyDeclLocalDecl = \ case
  LocalDecide _ _ -> pure Nothing
  LocalAssume _ p -> scanTyDeclAssume p

scanTyDeclDeclare :: Declare Name -> Check DeclTypeSig
scanTyDeclDeclare (MkDeclare ann tysig appForm decl) = prune $
  errorContext (WhileCheckingDeclare (getName appForm)) do
    (rappForm, rtysig) <- checkTypeAppFormTypeSigConsistency appForm tysig
    extendTyVars <- inferTypeAppForm' rappForm rtysig
    extendTyName <- inferTypeName rappForm decl
    name <- withQualified extendTyName.names extendTyName.checkEntity
    pure $ MkDeclTypeSig
      { anno = ann
      , rtysig
      , typeSynonym = isTypeSynonym decl
      , rappForm
      , tyVars = [extendTyVars]
      , name
      }
  where
    isTypeSynonym = \ case
      SynonymDecl _ ty -> Just ty
      _ -> Nothing

scanTyDeclAssume :: Assume Name -> Check (Maybe DeclTypeSig)
scanTyDeclAssume (MkAssume ann tysig appForm (Just (Type _tann)) _mTypically) = do
  -- declaration of a type
  errorContext (WhileCheckingAssume (getName appForm)) do
    (rappForm, rtysig) <- checkTypeAppFormTypeSigConsistency appForm tysig
    extendTyVars <- inferTypeAppForm' rappForm rtysig
    -- TODO: do we ever check the result kind?
    let
      extendTyName =
        makeKnownMany
          (appFormHeads rappForm)
          (KnownType (kindOfAppForm rappForm)
            (view appFormArgs rappForm)
            Nothing
          )

    name <- withQualified extendTyName.names extendTyName.checkEntity
    pure $ Just $ MkDeclTypeSig
      { anno = ann
      , rtysig
      , typeSynonym = Nothing
      , rappForm = rappForm
      , tyVars = [extendTyVars]
      , name = name
      }
scanTyDeclAssume _ = do
  pure Nothing

-- ----------------------------------------------------------------------------
-- Call-site Mixfix Pattern Matching
-- ----------------------------------------------------------------------------

-- | Check if a CheckEntity is a term (as opposed to a type, section, or type variable).
-- This is used to filter environment lookups when we specifically need term bindings.
isTermEntity :: (Unique, Name, CheckEntity) -> Bool
isTermEntity (_, _, KnownTerm _ _) = True
isTermEntity _ = False

-- | A type without the quantifier of a polymorphic function, whose variables
-- then read as the function's declaration names them.
withoutForall :: Type' n -> Type' n
withoutForall = \ case
  Forall _ _ t -> withoutForall t
  t            -> t

-- | The type to show for a pinned expression that is a name: its declared type,
-- so that a polymorphic function reads @FUNCTION FROM LIST OF a TO NUMBER@ and
-- not with the inference variable it was instantiated at. Any other
-- expression, and a name with no declaration known, is shown at the type it was
-- checked at.
declaredTypeOf :: Expr Resolved -> Type' Resolved -> Check (Type' Resolved)
declaredTypeOf e fallback = case e of
  App _ r [] -> do
    ei <- asks (.entityInfo)
    case Map.lookup (getUnique r) ei of
      Just (_, KnownTerm t _) -> applySubst (withoutForall t)
      _                       -> pure fallback
  _ -> pure fallback

-- | Is this a function type as it stands now? The type is read after the
-- substitution so far, and through type synonyms, which 'isFunctionType' does
-- not do: an inference variable that has been solved to a function, and a
-- name that stands for one (@DECLARE Pricer IS A FUNCTION FROM NUMBER TO
-- NUMBER@), are function types too.
isFunctionTypeNow :: Type' Resolved -> Check Bool
isFunctionTypeNow = go synonymExpansionFuel
  where
    go :: Int -> Type' Resolved -> Check Bool
    go fuel ty = do
      ty' <- applySubst ty
      case ty' of
        Fun {}        -> pure True
        Forall _ _ t  -> go fuel t
        TyApp _ n ts
          | fuel > 0  -> tryExpandTypeSynonym n ts >>= maybe (pure False) (go (fuel - 1))
        _             -> pure False

-- | Is this a type whose values cannot be compared, as it stands now? It is a
-- function type, or a type application with one among its arguments (a @LIST
-- OF@ functions, a @MAYBE@ of one, any constructor's), read after the
-- substitution so far and through type synonyms. The field types of a record
-- are not read: a record with a function field is a limit of the rule (spec
-- "Limits of this change").
holdsFunctionNow :: Type' Resolved -> Check Bool
holdsFunctionNow = go synonymExpansionFuel
  where
    go :: Int -> Type' Resolved -> Check Bool
    go fuel ty = do
      ty' <- applySubst ty
      case ty' of
        Fun {}        -> pure True
        Forall _ _ t  -> go fuel t
        TyApp _ n ts  -> do
          expanded <- if fuel > 0 then tryExpandTypeSynonym n ts else pure Nothing
          case expanded of
            Just t' -> go (fuel - 1) t'
            Nothing -> or <$> traverse (go fuel) ts
        _             -> pure False

-- | Does this type have a type variable of the rule in it, as the type stands
-- now, through type synonyms? A type variable, the one a @GIVEN a IS A TYPE@
-- brings into scope, stands for any type and may be a function.
mentionsTypeVariableNow :: Type' Resolved -> Check Bool
mentionsTypeVariableNow = go synonymExpansionFuel
  where
    go :: Int -> Type' Resolved -> Check Bool
    go fuel ty = do
      ty' <- applySubst ty
      case ty' of
        Fun _ onts r -> or <$> traverse (go fuel) (r : map optionallyNamedTypeType onts)
        Forall _ _ t -> go fuel t
        TyApp _ n ts -> do
          isVariable <- asks \ env -> case Map.lookup (getUnique n) env.entityInfo of
            Just (_, KnownTypeVariable) -> True
            _                           -> False
          expanded <- if fuel > 0 then tryExpandTypeSynonym n ts else pure Nothing
          case expanded of
            Just t'            -> go (fuel - 1) t'
            Nothing | isVariable -> pure True
                    | otherwise  -> or <$> traverse (go fuel) ts
        _            -> pure False

-- | Is this type settled, and without a function in it? It is read after the
-- substitution so far and through type synonyms, as 'holdsFunctionNow' reads
-- one, and is no when it is or holds a function, and no when any part of it is
-- an unsolved variable. The field types of a record are not read.
settledAndComparableNow :: Type' Resolved -> Check Bool
settledAndComparableNow = go synonymExpansionFuel
  where
    go :: Int -> Type' Resolved -> Check Bool
    go fuel ty = do
      ty' <- applySubst ty
      case ty' of
        Fun {}        -> pure False
        InfVar {}     -> pure False
        Forall _ _ t  -> go fuel t
        TyApp _ n ts  -> do
          expanded <- if fuel > 0 then tryExpandTypeSynonym n ts else pure Nothing
          case expanded of
            Just t' -> go (fuel - 1) t'
            Nothing -> and <$> traverse (go fuel) ts
        _             -> pure True

-- | Walk the type of a pinned value and the type of the slot it fills together,
-- after the substitution so far and through type synonyms. Is there an unsolved
-- variable in the value's type at a place where the slot holds a function, with
-- the known part of the value's type agreeing with the slot's everywhere else?
--
-- The known parts agree where both are applications of the same type
-- constructor to the same number of arguments, which are then walked in turn.
-- An unsolved variable agrees with whatever the slot has at its place, and is
-- the answer when that holds a function. A place where the slot is itself an
-- unsolved variable agrees, and holds nothing. Any other pair disagrees, and the
-- answer is no: unification reports the mismatch, which is the error the author
-- needs, not advice to pin something that can be compared.
unsolvedStandsWhereSlotHolds :: Type' Resolved -> Type' Resolved -> Check Bool
unsolvedStandsWhereSlotHolds value slot = (== Just True) <$> walk value slot
  where
    -- Nothing: the known parts disagree. Just b: they agree, and b says whether
    -- an unsolved variable of the value stands where the slot holds a function.
    walk :: Type' Resolved -> Type' Resolved -> Check (Maybe Bool)
    walk v s = do
      v' <- expandHeadNow v
      s' <- expandHeadNow s
      case (v', s') of
        (InfVar {}, _) -> Just <$> holdsFunctionNow s'
        (_, InfVar {}) -> pure (Just False)
        (TyApp _ n vs, TyApp _ m ss)
          | getUnique n == getUnique m, length vs == length ss ->
              fmap (fmap or . sequenceA) (zipWithM walk vs ss)
        _ -> pure Nothing

-- | The element type of a list type, as it stands now: after the substitution
-- so far and through type synonyms.
listElementNow :: Type' Resolved -> Check (Maybe (Type' Resolved))
listElementNow = go synonymExpansionFuel
  where
    go :: Int -> Type' Resolved -> Check (Maybe (Type' Resolved))
    go fuel ty = do
      ty' <- applySubst ty
      case ty' of
        TyApp _ n [e]
          | getUnique n == listUnique -> pure (Just e)
        TyApp _ n ts
          | fuel > 0 -> tryExpandTypeSynonym n ts >>= maybe (pure Nothing) (go (fuel - 1))
        _ -> pure Nothing

-- | Rebuild the annotation for a mixfix App when args have been restructured.
-- The generic ToConcreteNodes instance for App expects exactly two holes in the
-- payload (one for the function name, one for the args list as a whole), so we
-- must preserve that shape — emitting one hole per restructured arg would cause
-- `toNodes` to fail with InsufficientHoleFit, which in turn makes
-- `rangeOfNode` return Nothing for any enclosing node (e.g. a #EVAL directive,
-- breaking the "Track result" code lens on mixfix call sites).
rebuildMixfixAppAnno :: Anno -> Name -> [Expr Name] -> Anno
rebuildMixfixAppAnno origAnn funcName args =
  let funcHole = mkHoleWithSrcRange funcName
      argsHole = mkHoleWithSrcRangeHint (rangeOf args)
      newPayload = [funcHole, argsHole]
  in fixAnnoSrcRange $ set #payload newPayload origAnn

-- | Route-α support (SET-OPERATORS-SPEC §D7.1): is this resolved head a data
-- constructor? Read from the 'TypeInfo' annotation stamped by @resolveTerm'@.
-- 'Nothing'/ambiguous resolutions answer 'False', so the variadic rewrite
-- never fires on uncertain heads.
--
-- Boundary note (pinned by not-ok\/tc\/variadic-construction-limits.l4): the
-- stamp is applied via 'withRange', which silently skips RANGELESS names, so
-- a rangeless head never answers 'True' here. The infix spelling @1 Bag 2@,
-- which a phrase reads as @Bag 1 2@ with the name's own range, is kept from
-- the rescue by 'inferApp' instead, which asks for the rescue only when every
-- input is written after the constructor.
isConstructorKind :: Resolved -> Bool
isConstructorKind r = case getActual r of
  MkName cAnn _ -> case cAnn.extra.resolvedInfo of
    Just (TypeInfo _ (Just Constructor)) -> True
    _ -> False

-- | Could the variadic-construction rescue of 'inferApp' apply to a call
-- headed by this name? It applies to a data constructor with exactly one
-- parameter, of a LIST type, and to nothing else, so when no term in scope
-- under the name has that shape the rescue can only check the arguments
-- again and fail as the direct attempt did, bar the overload pre-filter
-- ('appCandidateFilter'), which the rescue does not apply.
--
-- Answers from every term in scope under the name, before the filtering by
-- section and by local binding that 'resolveTerm' does, so it can say 'True'
-- where the rescue would find nothing and never 'False' where it would find
-- something. It does not fork: a name with several candidates answers once.
couldCollectVariadically :: Name -> Check Bool
couldCollectVariadically n = do
  options <- lookupRawNameInEnvironment (rawName n)
  pure $ or [ oneListParameter ty | (_, _, KnownTerm ty Constructor) <- options ]
  where
    oneListParameter :: Type' Resolved -> Bool
    oneListParameter = \ case
      Forall _ _ t -> oneListParameter t
      Fun _ [MkOptionallyNamedType _ _ argT] _ -> isListTyCon argT
      _ -> False

-- | Is this type an application of the builtin LIST type constructor?
isListTyCon :: Type' Resolved -> Bool
isListTyCon (TyApp _ n _) = getUnique n == getUnique listRef
isListTyCon _ = False

-- | Collect application arguments into a synthesized List literal. The
-- annotation carries the args' real source range in a single hole — the
-- shape the generic ToConcreteNodes instance for List expects — so range
-- resolution (e.g. #EVAL code lenses) keeps working on rewritten sites.
collectIntoListLiteral :: [Expr Name] -> Expr Name
collectIntoListLiteral args =
  let hole = mkHoleWithSrcRangeHint (rangeOf args)
      lAnn = fixAnnoSrcRange (set #payload [hole] emptyAnno)
  in List lAnn args

-- | Push a section's name (and any AKA aliases) onto the 'sectionStack' for the
-- duration of the action. Anonymous sections (no name) leave the stack
-- unchanged. Used by every phase that recurses into sections so that both the
-- qualified-name generation ('withQualified') and the lexical resolution
-- ('resolveTerm''/'resolveType') see a consistent section path.
withSectionStack :: Maybe Name -> Maybe (Aka Name) -> Check a -> Check a
withSectionStack mname maka = case mname of
  Nothing -> id
  Just n  -> pushSection (rawNameToText <$> (rawName n :| maybe [] akaToRawNames maka))
  where
    akaToRawNames :: Aka Name -> [RawName]
    akaToRawNames (MkAka _ ns) = fmap rawName ns

scanFunSigModule :: Module Name -> Check [FunTypeSig]
scanFunSigModule (MkModule _ _ sects) =
  scanFunSigSection sects

scanFunSigSection :: Section Name -> Check [FunTypeSig]
scanFunSigSection (MkSection _ name maka _ topDecls) =
  withSectionStack name maka $ concat <$> traverse scanFunSigTopLevel topDecls

scanFunSigTopLevel :: TopDecl Name -> Check [FunTypeSig]
scanFunSigTopLevel = \ case
  Declare   _ _ -> pure []
  Decide    _ p -> List.singleton <$> scanFunSigDecide p
  Assume    _ p -> maybeToList <$> scanFunSigAssume p
  Directive _ _ -> pure []
  Import    _ _ -> pure []
  Section   _ s -> scanFunSigSection s
  Timezone  _ _ -> pure []

scanFunSigLocalDecl :: LocalDecl Name -> Check (Maybe FunTypeSig)
scanFunSigLocalDecl = \ case
  LocalDecide _ p -> Just <$> scanFunSigDecide p
  LocalAssume _ p -> scanFunSigAssume p

scanFunSigDecide :: Decide Name -> Check FunTypeSig
scanFunSigDecide d@(MkDecide _ tysig appForm _) = prune $
  decideErrorContext d do
    refuseTypesLeftOut d
    (inputsSig, givenInputs) <- clauseInputsAgainstGiven d
    (rappForm, rtysig, extendsTySig) <- checkTermAppFormTypeSigConsistency appForm inputsSig
    unboundInputs <- extendKnownMany extendsTySig (givenInputsInScope givenInputs)
    -- Determine if this DECIDE is a synthetic computed field function
    cfMap <- asks (.computedFields)
    let funcRawName = rawName (getName appForm)
        kind = if any (Set.member funcRawName) (Map.elems cfMap)
               then ComputedSelector else Computable
    (ce, rt, result, extendsAppForm) <- extendKnownMany extendsTySig do
      inferTermAppForm rappForm rtysig
    -- Override TermKind: use ComputedSelector for computed field functions
    let ce' = case ce of
          KnownTerm t _ -> KnownTerm t kind
          other         -> other
    dty <- setAnnResolvedType rt (Just kind) d
    name <- withQualified (appFormHeads rappForm) ce'
    -- Extract mixfix pattern info by comparing AppForm against GIVEN parameters
    mMixfix <- applyFixityAnnotation (getAnno d) (getName appForm) (extractMixfixInfo tysig appForm)
    -- For mixfix functions, also register under the canonical name
    -- (e.g., "tax on _ item costing _ as GST in _") as an alias.
    -- This enables unambiguous resolution when multiple mixfix functions
    -- share the same first keyword.
    name' <- case (mMixfix, name.names) of
      (Just info, origResolved:_) -> do
        canonResolved <- defAka origResolved (canonicalMixfixNameOf info origResolved)
        pure name { names = name.names ++ [canonResolved] }
      _ -> pure name
    pure $ MkFunTypeSig
      { anno = getAnno dty
      , rtysig
      , rappForm
      , resultType = result
      , name = name'
      , arguments = extendsTySig <> extendsAppForm <> unboundInputs
      , mixfixInfo = mMixfix
      }

-- | A rule that says @IS A TYPE@ works for any type, and must write all its
-- types: its @GIVETH@ and the type of each input (Open Rulings, TYPES, option
-- 5, ruled 2026-12-26). A type left out of such a rule is settled by the first
-- use that meets it, to the rule's own type variable, which no caller can
-- instantiate; the rule then accepts calls at different types as one, and an
-- ordinary rule it calls is fixed to a type variable that exists nowhere else
-- ('L4.TypeCheck.Types.getEntityInfo', option 4).
--
-- The language fixes no result type: @DECIDE f x IF e@ reads like a test but
-- takes an @e@ of any type, so a missing @GIVETH@ is always a missing type.
--
-- Only the rule that says @IS A TYPE@ itself is held to it: the check reads the
-- rule's own @GIVEN@. A definition inside one, written without @IS A TYPE@,
-- is an ordinary rule and may leave its types out; so is a rule under a
-- section @GIVEN@, which does not write the section's type variable itself.
-- A rule with several clauses is read by the @GIVEN@ it is written with.
refuseTypesLeftOut :: Decide Name -> Check ()
refuseTypesLeftOut (MkDecide _ tysig@(MkTypeSig _ (MkGivenSig _ otns) mgiveth) appForm _)
  | any declaresType otns
  , let noGiveth = isNothing mgiveth
        untyped  = [ n | MkOptionallyTypedName _ n Nothing _ <- otns ]
  , noGiveth || not (null untyped)
  = addError (RuleLeavesTypesOut (ruleName tysig appForm) noGiveth untyped)
  | otherwise = pure ()
  where
    declaresType (MkOptionallyTypedName _ _ (Just (Type _)) _) = True
    declaresType _                                              = False
    -- A mixfix rule is named at its first keyword, as 'scanFunSigDecide' names
    -- it, and not by the input that stands first in the line: the line
    -- @x `is same as` y MEANS …@ defines @is same as@.
    ruleName sig af@(MkAppForm _ headName args _) =
      case extractMixfixInfo sig af of
        Just info
          | k : _ <- [ n | (n, MixfixKeyword _) <- zip (headName : args) info.pattern ] -> k
        _ -> headName

-- | The name a mixfix rule's calls refer to, such as @_ plus _@. It carries
-- the location of the rule's own name, read off a hole as a clause's
-- generated name's is, and none of its tokens, so that go to definition from
-- a call, and an error that names the rule, point at the rule: in an
-- importing module too, where the rule's own definition is not in the syntax
-- tree.
canonicalMixfixNameOf :: MixfixInfo -> Resolved -> Name
canonicalMixfixNameOf info rule =
  MkName (mkAnno [mkHoleWithSrcRangeHint (rangeOf rule)]) (canonicalMixfixName info)

scanFunSigAssume :: Assume Name -> Check (Maybe FunTypeSig)
scanFunSigAssume (MkAssume _ _     _       (Just (Type _tann)) _mTypically) = pure Nothing
scanFunSigAssume a@(MkAssume _ tysig appForm mt _mTypically) = do
  -- declaration of a term
  let tysig' = mergeResultTypeInto tysig mt
  errorContext (WhileCheckingAssume (getName appForm)) do
    (rappForm, rtysig, extendsTySig) <- checkTermAppFormTypeSigConsistency appForm tysig'
    (ce, rt, result, extendsAppForm) <- inferTermAppForm rappForm rtysig
    aty <- setAnnResolvedType rt (Just Assumed) a
    name <- withQualified (appFormHeads rappForm) ce
    -- Extract mixfix pattern info by comparing AppForm against GIVEN parameters
    mMixfix <- applyFixityAnnotation (getAnno a) (getName appForm) (extractMixfixInfo tysig' appForm)
    -- For mixfix functions, also register under the canonical name
    name' <- case (mMixfix, name.names) of
      (Just info, origResolved:_) -> do
        canonResolved <- defAka origResolved (canonicalMixfixNameOf info origResolved)
        pure name { names = name.names ++ [canonResolved] }
      _ -> pure name
    pure $ Just $ MkFunTypeSig
      { anno = getAnno aty
      , rtysig
      , rappForm = rappForm
      , resultType = result
      , name = name'
      , arguments = extendsTySig <> extendsAppForm
      , mixfixInfo = mMixfix
      }
  where
    -- In the specific case where we have no GIVETH, but a type for the ASSUME itself,
    -- we merge the GIVEN part with the ASSUME type to get a full type signature.
    --
    -- If we don't do that, something like
    --
    -- @
    -- GIVEN a
    -- ASSUME foo IS AN a
    -- @
    --
    -- would go wrong, because the pre-scan would ignore the use of the type variable
    -- and we could no longer get a polymorphic type.
    --
    mergeResultTypeInto :: TypeSig Name -> Maybe (Type' Name) -> TypeSig Name
    mergeResultTypeInto typesig@(MkTypeSig _ (MkGivenSig _ []) Nothing) (Just _) =
      typesig
    mergeResultTypeInto (MkTypeSig ann given Nothing) (Just t) =
      MkTypeSig ann given (Just (MkGivethSig emptyAnno t))
    mergeResultTypeInto typesig _ =
      typesig

-- | Resolve a fixity annotation (@infixl\/@infixr\/@infix) attached to a
-- definition against the definition's mixfix pattern. Only a plain binary
-- infix operator (pattern @_ op _@) can carry fixity, and the priority must
-- be an integer between 1 and 9. On success, returns the 'MixfixInfo' with
-- its 'fixity' field populated; the fixity then travels with the mixfix
-- registry, including across imports. A fixity annotation on anything that
-- is not a binary infix operator is ignored with a warning; a malformed
-- priority is an error.
applyFixityAnnotation :: Anno -> Name -> Maybe MixfixInfo -> Check (Maybe MixfixInfo)
applyFixityAnnotation ann defName mMixfix =
  case ann ^. annFixity of
    Nothing -> pure mMixfix
    Just fx@(MkFixity _ dir payload) ->
      case mMixfix of
        Just info | isBinaryInfixPattern info ->
          case parseFixityPriority payload of
            Just prio -> pure (Just info { fixity = Just (prio, dir) })
            Nothing -> do
              addError (FixityAnnotationMalformed (rangeOf fx) (fixityHerald dir <> payload))
              pure mMixfix
        _ -> do
          addWarning (FixityIgnoredNonBinary (rawName defName) (rangeOf fx))
          pure mMixfix

-- | Parse the payload of a fixity annotation: a single integer between
-- 1 and 9, and nothing else.
parseFixityPriority :: Text -> Maybe Int
parseFixityPriority t = do
  n <- readMaybe (Text.unpack (Text.strip t))
  guard (1 <= n && n <= 9)
  pure n

-- ----------------------------------------------------------------------------
-- Desugaring Utilities
-- ----------------------------------------------------------------------------

desugarBinOpToFunction :: RawName -> Expr Name -> Anno -> Expr Name -> Expr Name -> Check (Expr Name)
desugarBinOpToFunction name g ann e1 e2 = do
  args <- rewriteBinOpAnno g e1 e2
  pure $ App (annoNoFunName ann args) (MkName emptyAnno name) args
  where
  annoNoFunName a as =
    fixAnnoSrcRange
      Anno
        { extra = a.extra
        , range = a.range
        , payload = [mkHoleWithSrcRangeHint Nothing, mkHoleWithSrcRange as]
        }

desugarUnaryOpToFunction :: RawName -> Expr Name -> Anno -> Expr Name -> Check (Expr Name)
desugarUnaryOpToFunction name g ann e  = do
  args <- rewriteUnaryOpAnno g e
  pure $ App (annoNoFunName ann args) (MkName emptyAnno name) args
  where
  annoNoFunName a as =
    fixAnnoSrcRange
      Anno
        { extra = a.extra
        , range = a.range
        , payload = [mkHoleWithSrcRangeHint Nothing, mkHoleWithSrcRange as]
        }

-- | Infer the call that 'desugarBinOpToFunction' or 'desugarUnaryOpToFunction'
-- made of an operator expression. The given contexts ('binaryOperands',
-- 'prefixOperand') name its operands in a type error after the operator the
-- author wrote, not after the function it is checked as, such as @__PLUS__@
-- for @+@ (predefined, or an overload the source defines).
inferOperatorApp :: Maybe (Int -> ExpectationContext) -> Expr Name -> Check (Expr Resolved, Type' Resolved)
inferOperatorApp argContext = \ case
  App ann n es -> inferApp argContext ann n es
  e            -> inferExpr' Nothing e

-- | The operands of a binary operator expression with this annotation, by
-- position. 'Nothing' if the operator is not written in the source.
binaryOperands :: Anno -> Maybe (Int -> ExpectationContext)
binaryOperands ann = (\ op i -> ExpectOperatorArgContext op (Just i)) <$> operatorAsWritten ann

-- | The operand of a prefix operator expression, such as NOT, with this
-- annotation. 'Nothing' if the operator is not written in the source.
prefixOperand :: Anno -> Maybe (Int -> ExpectationContext)
prefixOperand ann = (\ op _ -> ExpectOperatorArgContext op Nothing) <$> operatorAsWritten ann

-- | An operator as its author wrote it, such as @+@, @PLUS@ or @AT LEAST@: the
-- tokens in the annotation of the operator expression, without parentheses
-- written around the expression. 'Nothing' if there are none, as for the NOT
-- of @l UNLESS r@.
operatorAsWritten :: Anno -> Maybe Text
operatorAsWritten ann =
  case [ Lexer.displayPosToken t
       | AnnoCsn _ cluster <- ann.payload
       , t <- cluster.payload.tokens
       , t.payload `notElem` [Lexer.TSymbols Lexer.TPOpen, Lexer.TSymbols Lexer.TPClose]
       ] of
    []  -> Nothing
    ops -> Just (Text.unwords ops)

-- | Set the inert context for Inert nodes and convert string literals to Inert.
-- String literals are only converted when they appear as direct operands of
-- boolean operators (AND/OR/RAnd/ROr), not inside other expressions.
-- When descending into nested boolean operators, the context is updated:
-- AND/RAnd -> InertCtxAnd, OR/ROr -> InertCtxOr.
setInertContext :: InertContext -> Expr Name -> Expr Name
setInertContext = go True  -- True = we're at top level or direct boolean operand
  where
    -- go True means we should convert strings to Inert (direct boolean operand)
    -- go False means we should preserve strings (inside other expressions)
    go convertStrings ctx = \ case
      Inert ann txt _ -> Inert ann txt ctx
      -- String literals in direct boolean context become Inert nodes
      Lit ann (StringLit _ txt) | convertStrings -> Inert ann txt ctx
      -- Boolean operators: update context when descending into nested operators
      And ann e1 e2 -> And ann (go True InertCtxAnd e1) (go True InertCtxAnd e2)
      Or ann e1 e2 -> Or ann (go True InertCtxOr e1) (go True InertCtxOr e2)
      RAnd ann e1 e2 -> RAnd ann (go True InertCtxAnd e1) (go True InertCtxAnd e2)
      ROr ann e1 e2 -> ROr ann (go True InertCtxOr e1) (go True InertCtxOr e2)
      -- NOT is boolean but its operand should still convert strings, inheriting context
      Not ann e -> Not ann (go True ctx e)
      -- IMPLIES is boolean, inheriting context
      Implies ann e1 e2 -> Implies ann (go True ctx e1) (go True ctx e2)
      -- Non-boolean operators: stop converting strings in their operands
      Equals ann e1 e2 -> Equals ann (go False ctx e1) (go False ctx e2)
      Plus ann e1 e2 -> Plus ann (go False ctx e1) (go False ctx e2)
      Minus ann e1 e2 -> Minus ann (go False ctx e1) (go False ctx e2)
      Times ann e1 e2 -> Times ann (go False ctx e1) (go False ctx e2)
      DividedBy ann e1 e2 -> DividedBy ann (go False ctx e1) (go False ctx e2)
      Modulo ann e1 e2 -> Modulo ann (go False ctx e1) (go False ctx e2)
      Cons ann e1 e2 -> Cons ann (go False ctx e1) (go False ctx e2)
      Leq ann e1 e2 -> Leq ann (go False ctx e1) (go False ctx e2)
      Geq ann e1 e2 -> Geq ann (go False ctx e1) (go False ctx e2)
      Lt ann e1 e2 -> Lt ann (go False ctx e1) (go False ctx e2)
      Gt ann e1 e2 -> Gt ann (go False ctx e1) (go False ctx e2)
      Proj ann e n -> Proj ann (go False ctx e) n
      Lam ann sig e -> Lam ann sig (go False ctx e)
      App ann n es -> App ann n (map (go False ctx) es)
      AppNamed ann n nes order -> AppNamed ann n (map (goNamed ctx) nes) order
      Update ann e nes target -> Update ann (go False ctx e) (map (goNamed ctx) nes) target
      Phrase ann es -> Phrase ann (map (go False ctx) es)
      IfThenElse ann b t e -> IfThenElse ann (go True ctx b) (go False ctx t) (go False ctx e)
      MultiWayIf ann gs o -> MultiWayIf ann (map (goGuarded ctx) gs) (go False ctx o)
      Regulative ann obl -> Regulative ann (goObl ctx obl)
      Ended ann ends part next -> Ended ann (map (goEnding ctx) ends) (go False ctx part) (fmap (go False ctx) next)
      Consider ann e branches -> Consider ann (go False ctx e) (map (goBranch ctx) branches)
      Percent ann e -> Percent ann (go False ctx e)
      List ann es -> List ann (map (go False ctx) es)
      Where ann e ds -> Where ann (go convertStrings ctx e) (map (goLocalDecl ctx) ds)
      LetIn ann ds e -> LetIn ann (map (goLocalDecl ctx) ds) (go convertStrings ctx e)
      Event ann ev -> Event ann (goEvent ctx ev)
      Fetch ann e -> Fetch ann (go False ctx e)
      Env ann e -> Env ann (go False ctx e)
      Post ann e1 e2 e3 -> Post ann (go False ctx e1) (go False ctx e2) (go False ctx e3)
      Record ann mParty cell val off mHence -> Record ann (fmap (go False ctx) mParty) (go False ctx cell) (go False ctx val) off (fmap (go False ctx) mHence)
      ReadCell ann mParty off mode cell -> ReadCell ann (fmap (go False ctx) mParty) off mode (go False ctx cell)
      ReadNorm ann w mk mParty m con n b asOf -> ReadNorm ann w mk (fmap (go False ctx) mParty) m con n b (fmap (go False ctx) asOf)
      Concat ann es -> Concat ann (map (go False ctx) es)
      AsString ann e -> AsString ann (go False ctx e)
      Breach ann mp mr -> Breach ann (fmap (go False ctx) mp) (fmap (go False ctx) mr)
      -- 'go False' on the message, NOT 'go True': the REFUSE message is a string
      -- literal and must STAY one. Converting it to an 'Inert' node here would
      -- make @TRUE AND REFUSE "x"@ carry a non-literal message, which the type
      -- checker rejects and the machine cannot read.
      Refuse ann m -> Refuse ann (go False ctx m)
      -- Other leaves don't need transformation
      e@Lit{} -> e
      e@Lifecycle{} -> e

    goNamed ctx' (MkNamedExpr ann n e) = MkNamedExpr ann n (go False ctx' e)
    goGuarded ctx' (MkGuardedExpr ann c f) = MkGuardedExpr ann (go True ctx' c) (go False ctx' f)
    goObl ctx' (MkDeonton ann subj action opens due line mjoin hence lest) =
      MkDeonton ann (goSubject ctx' subj) (goRAction ctx' action) (fmap (goOpening ctx') opens) (fmap (goDeadline ctx') due) (fmap (goEnding ctx') line) (fmap (goJoin ctx') mjoin) (fmap (go False ctx') hence) (fmap (go False ctx') lest)
    goEnding ctx' = \ case
      EndsUpon ann acts next -> EndsUpon ann (map (goEndingAct ctx') acts) (fmap (go False ctx') next)
      EndsOnDay ann day notice back next ->
        EndsOnDay ann (case day of { OnDay a e -> OnDay a (go False ctx' e); AfterLength a e -> AfterLength a (go False ctx' e) }) (fmap (goEndingAct ctx') notice) (fmap (goEndingAct ctx') back) (fmap (go False ctx') next)
    goEndingAct ctx' (MkEndingAct ann who action opens due) =
      MkEndingAct ann (case who of { OneParty pann e -> OneParty pann (go False ctx' e); AnyParty pann -> AnyParty pann })
        (goRAction ctx' action) (fmap (goOpening ctx') opens) (fmap (goDeadline ctx') due)
    goJoin ctx' = \ case
      JoinOnce ann th due -> JoinOnce ann th (fmap (goDeadline ctx') due)
      JoinUpon ann ue due -> JoinUpon ann ue (fmap (goDeadline ctx') due)
    goDeadline ctx' = \ case
      MkDeadline ann d ma -> MkDeadline ann (go False ctx' d) (fmap (goAnchor ctx') ma)
      MkBefore ann e      -> MkBefore ann (go False ctx' e)
    goOpening ctx' (MkOpening ann d ma) = MkOpening ann (go False ctx' d) (fmap (goAnchor ctx') ma)
    goAnchor ctx' = \ case
      AnchorAt ann e -> AnchorAt ann (go False ctx' e)
      a              -> a
    goSubject ctx' = \ case
      Party ann party -> Party ann (go False ctx' party)
      -- The filter is a BOOLEAN context ('go True'); the roll is a LIST, so it
      -- is not one.
      Every ann mCast v mRoll mFilter ->
        Every ann mCast v (fmap (go False ctx') mRoll) (fmap (goFilter ctx') mFilter)
    goFilter ctx' = \ case
      Who ann e   -> Who ann (go True ctx' e)
      Whose ann e -> Whose ann (go True ctx' e)
    goRAction ctx' (MkAction ann modal pat provided) =
      MkAction ann modal pat (fmap (go False ctx') provided)
    goBranch ctx' (MkBranch ann lhs e) = MkBranch ann lhs (go False ctx' e)
    goLocalDecl ctx' = \ case
      LocalDecide ann d -> LocalDecide ann (goDecide ctx' d)
      LocalAssume ann a -> LocalAssume ann a
    goDecide ctx' (MkDecide ann tysig appform e) = MkDecide ann tysig appform (go False ctx' e)
    goEvent ctx' (MkEvent ann p a t atFirst) = MkEvent ann (go False ctx' p) (go False ctx' a) (go False ctx' t) atFirst

-- | Rewrite the 'Anno' of the given arguments @'NonEmpty' ('Expr' 'Name)'@ to
-- include the concrete syntax nodes of the 'Anno' in the @'Expr' 'Name'@.
--
-- Let's assume an 'Expr' for the code:
--
-- @
--   1 PLUS 2
-- @
--
-- We want to desugar this to use a prefix function:
--
-- @
--   \_\_PLUS\_\_ 1 2
-- @
--
-- To make exactprinting still faithful to the original sources, we need
-- to be very careful that it is printed the same way. First, let's look at the
-- 'Anno' for the @1 PLUS 2@ expression:
-- (a @_@ marks an 'AnnoHole'):
--
-- @
--   _ PLUS _
-- @
--
-- The 'Anno' of a function looks like '_ [OF] _', so two holes, one for the name of the function
-- and one for *all* arguments of the function. The first hole is easy to manage, just make
-- sure the 'Name' of the function has an 'emptyAnno', then it is basically skipped over.
-- For the second hole to accurately reproduce the same concrete syntax nodes, we need to be more
-- careful.
--
-- We need to massage now the concrete syntax nodes of '_ PLUS _' into the arguments
-- of the prefix function notation.
-- For each 'AnnoHole' in the original 'Anno', we get all the 'AnnoCsn' that come
-- afterwards and attach them to the 'Anno' of the argument.
-- Note, for the first element, we need to do the same thing for leading 'AnnoCsn' elements.
-- The finalised 'Anno' of each argument should then look like:
--
-- @
--   [[_, " PLUS "], [_]]
-- @
--
-- where the inner holes are then filled by the underlying @'Expr' 'Name'@.
--
-- This works also nicely for parenthesis, the expression @(1 PLUS 2)@
-- is then translated to:
--
-- @
--   [["(", _, " PLUS "], [_, ")"]]
-- @
rewriteBinOpAnno :: Expr Name -> Expr Name -> Expr Name -> Check [Expr Name]
rewriteBinOpAnno expr e1 e2 =
    case csnSlices of
    [beforeFirst, beforeSecond, after] ->
      pure
        [ e1 & annoOf %~ surroundWithCsn beforeFirst beforeSecond
        , e2 & annoOf %~ surroundWithCsn [] after
        ]
    _slices -> do
      addError $ DesugarAnnoRewritingError expr (HoleInfo 2 numberOfAnnoHoles)
      pure []
 where
  annoPieces = (getAnno expr).payload
  csnSlices = splitWhen (isJust . preview #_AnnoHole) annoPieces
  numberOfAnnoHoles = length $ filter (isJust . preview #_AnnoHole) annoPieces

-- | Just like 'rewriteBinOpAnno', but special case for unary function
rewriteUnaryOpAnno :: Expr Name -> Expr Name -> Check [Expr Name]
rewriteUnaryOpAnno expr e =
    case csnSlices of
    [before, after] ->
      pure
        [ e & annoOf %~ surroundWithCsn before after
        ]
    _slices -> do
      addError $ DesugarAnnoRewritingError expr (HoleInfo 2 numberOfAnnoHoles)
      pure []
 where
  annoPieces = (getAnno expr).payload
  csnSlices = splitWhen (isJust . preview #_AnnoHole) annoPieces
  numberOfAnnoHoles = length $ filter (isJust . preview #_AnnoHole) annoPieces

-- | Internal function that takes two lists of concrete syntax nodes and
-- embeds them into the given 'Anno'.
surroundWithCsn :: [AnnoElement] -> [AnnoElement] -> Anno -> Anno
surroundWithCsn before after a =
  fixAnnoSrcRange
    Anno
      { extra = a.extra
      , range = a.range
      , payload = before <> a.payload <> after
      }

-- ----------------------------------------------------------------------------
-- Typecheck Utils
-- ----------------------------------------------------------------------------

-- NOTE: 'severity' now lives in L4.TypeCheck.Types (single canonical
-- mapping, shared with candidate viability and the diagnostic renderers)
-- and is re-exported from here.

prettyCheckErrorWithContext :: CheckErrorWithContext -> [Text]
prettyCheckErrorWithContext (MkCheckErrorWithContext e ctx) =
  prettyCheckErrorContext ctx (prettyCheckError e)

prettyCheckErrorContext :: CheckErrorContext -> [Text] -> [Text]
prettyCheckErrorContext None                             e = e
prettyCheckErrorContext (WhileCheckingDeclare n ctx)     e =
  [ "I found a problem while checking the type declaration of " <> quotedName n <> ":" ]
  <> map ("  " <>) (prettyCheckErrorContext ctx e)
prettyCheckErrorContext (WhileCheckingDecide n ctx)      e =
  [ "I found a problem while checking the definition of " <> quotedName n <> ":" ]
  <> map ("  " <>) (prettyCheckErrorContext ctx e)
prettyCheckErrorContext (WhileCheckingAssume n ctx)      e =
  [ "I found a problem while checking the assumption of " <> quotedName n <> ":" ]
  <> map ("  " <>) (prettyCheckErrorContext ctx e)
prettyCheckErrorContext (WhileCheckingExpression _e ctx) e = prettyCheckErrorContext ctx e
prettyCheckErrorContext (WhileCheckingPattern _p ctx)    e = prettyCheckErrorContext ctx e
prettyCheckErrorContext (WhileCheckingType _t ctx)       e = prettyCheckErrorContext ctx e

-- | The fork's words as the diagnostics spell them; reads the printer's
-- 'L4.Print.uponEachWords'. A re-spelling therefore changes that one definition,
-- its parser twin 'L4.Parser.uponEach', the goldens that quote this message —
-- and the hand-counted padding in 'prettyCheckError' below, which aligns the two
-- alternatives' trailing comments and is sized for a nine-character fork.
forkWordsText :: Text
forkWordsText = Text.strip (prettyLayout (MkUponEach emptyAnno))

-- | The lifecycle anchor's words as a drafter wrote them, for diagnostics
-- ('L4.Print' is the printer's copy).
anchorWords :: Anchor n -> Text
anchorWords = maybe "…" lifecyclePointWords . lifecyclePointOfAnchor

-- | One line per type parameter a JSONDECODE's type mentions, each with the
-- line it is given on, as in @GIVEN a IS A TYPE, on line 3@: the GIVEN can be
-- in another definition than the decode (smucclaw/l4-ide#1078).
typeParameterLines :: [Resolved] -> [Text]
typeParameterLines params =
  [ "  GIVEN " <> prettyLayout (getName p) <> " IS A TYPE"
      <> maybe "" (\ rng -> ", on line " <> Text.pack (show rng.start.line)) (rangeOf (getOriginal p))
  | p <- params
  ]

-- | The type parameters a JSONDECODE's message names, as a reader would list
-- them: @a@, @a and b@, @a, b and c@.
parameterList :: [Resolved] -> Text
parameterList params = case reverse (map (prettyLayout . getName) params) of
  [] -> ""
  [one] -> one
  lastOne : rest -> Text.intercalate ", " (reverse rest) <> " and " <> lastOne

-- | A type as it would be written after GIVETH, article included, with each
-- of the type parameters replaced by a stand-in for the type the reader
-- expects there: @A FUNCTION FROM STRING TO EITHER OF STRING, <the type you
-- expect>@. Printed as source ('prettyLayout'), so the line can be copied.
withTypesYouExpect :: [Resolved] -> Type' Resolved -> Text
withTypesYouExpect params ty = article <> printed
  where
    stands = [ (getUnique p, "jsondecodeStandIn" <> Text.pack (show i), standIn p) | (i, p) <- zip [(1 :: Int) ..] params ]
    standIn p = case params of
      [_] -> "<the type you expect>"
      _ -> "<the type you expect for " <> prettyLayout (getName p) <> ">"
    rename r = case [ mark | (u, mark, _) <- stands, u == getUnique r ] of
      mark : _ -> Def (getUnique r) (MkName emptyAnno (NormalName mark))
      [] -> r
    printed = List.foldl' (\ t (_, mark, text) -> Text.replace mark text t) (prettyLayout (Optics.over (gplate @Resolved) rename ty)) stands
    article = case Text.uncons printed of
      Just (c, _) | c `elem` ("AEIOU" :: String) -> "AN "
      _ -> "A "

prettyCheckError :: CheckError -> [Text]
prettyCheckError (SuspiciousClausePattern headName hasGiven binder ctor) =
  [ "The pattern " <> quotedName (getName binder) <> " in this clause of " <> quotedName headName
      <> " is a new name, which matches every input."
  , "It is very close to " <> quotedName (getName ctor) <> ", a value of its input's type that no clause matches."
  , "If you meant that value, correct the spelling; if you meant to match anything, "
      <> (if hasGiven then "use the input's GIVEN name." else "write `_` in backquotes.")
  ]
prettyCheckError (OutsideMeaningNotTaken note)              =
  [ name <> " here is " <> what <> "."
  , "So L4 did not look for another meaning of it outside this rule. There " <> (if several then "are" else "is") <> ":"
  , ""
  ]
  <> map (("  " <>) . said) (take 4 note.meanings)
  <> [ "  and " <> Text.show (length note.meanings - 4) <> " more" | length note.meanings > 4 ]
  <> [""]
  <> advice
  where
    name = quotedName note.usedName
    several = length note.meanings > 1
    thatOne = if several then "one of those" else "that one"
    (what, advice) = case note.keptAs of
      KeptInput ->
        ( "an input for which no type is written"
        , orWriteType "the input" "" ("GIVEN " <> prettyLayout note.usedName <> " IS A ...")
        )
      KeptDefinition ->
        ( "defined in this rule, with no GIVETH"
        , orWriteType "the one in this rule" " above it" "GIVETH A ..."
        )
      KeptOtherName ->
        ( "a name given inside this rule"
        , ["If you mean " <> thatOne <> ", give the one in this rule another name."]
        )
    orWriteType which where_ code =
      [ "If you mean " <> thatOne <> ", give " <> which <> " another name."
      , "Or, if " <> which <> " is not a function, write its type" <> where_ <> ":"
      , ""
      , "  " <> code
      ]
    said m =
      "the " <> noun m.sort <> " " <> name <> maybe "" (\ t -> " of " <> quotedName t) m.ofType
        <> maybe " (predefined)" (const "") m.at <> definedAt m.at
    noun = \ case
      Constructor      -> "constructor"
      Selector         -> "field"
      ComputedSelector -> "field"
      _                -> "function"
prettyCheckError (SuspiciousBinderPattern binder ctor)     =
  [ "This CONSIDER branch introduces a new name"
  , ""
  , "  " <> quotedName (getName binder)
  , ""
  , "which matches every remaining case. But its name is very close to"
  , ""
  , "  " <> quotedName (getName ctor)
  , ""
  , "a constructor of the type being matched that no other branch covers."
  , "If you meant the constructor, fix the spelling; if you meant a"
  , "catch-all, consider OTHERWISE or a name unlike any constructor."
  ]
prettyCheckError (UnreadImplicitSupply callee binder)       =
  [ "This call supplies"
  , ""
  , "  " <> quotedName (getName binder)
  , ""
  , "but " <> quotedName (getName callee) <> " does not read it -- not in its own"
  , "body, and not through anything it calls. There is nowhere for the value to"
  , "go, so the override would do nothing."
  , ""
  , "Supply it to whichever definition does read it, or drop it from this call."
  ]
prettyCheckError (AmbiguousImplicitSupply callee binder)   =
  [ "This call supplies"
  , ""
  , "  " <> quotedName (getName binder)
  , ""
  , "but " <> quotedName (getName callee) <> " reads more than one input of that"
  , "name, and this one is neither of them, so there is no way to tell which was"
  , "meant."
  , ""
  , "Rename one of them, or hoist them to a common section heading if they are"
  , "one thing."
  ]
prettyCheckError (MisdeliveredImplicitSupply callee checked receives) =
  [ "This call supplies"
  , ""
  , "  " <> quotedName (getName checked)
  , ""
  , "but " <> quotedName (getName callee) <> " reads a different input of that name,"
  , "declared under another section heading:"
  , ""
  , "  " <> quotedName (getName receives)
  , ""
  , "and the two were declared at different types. The value here was checked"
  , "against the first and would be delivered to the second, so nothing ever"
  , "checks it against the type it arrives at."
  , ""
  , "Rename one of them, or hoist them to a common section heading if they are"
  , "one thing."
  ]
prettyCheckError (AmbiguousRootBinders root spelling binders) =
  [ "Working out"
  , ""
  , "  " <> quotedName (getName root)
  , ""
  , "needs more than one section input spelled"
  , ""
  , "  " <> quotedName spelling
  , ""
  , "and there is no way to say which of them a value is for -- whichever one you"
  , "supplied, the other would still have no value."
  , ""
  , "The inputs are:"
  ] ++ map (\ b -> "  " <> prettyResolvedWithRange b) binders ++
  [ ""
  , "Hoist them to a common section heading if they are one thing, rename one of"
  , "them, or bridge at the call so that only one of them reaches here:"
  , ""
  , "  <the rule that reads the other one> WITH " <> prettyLayout spelling
      <> " IS " <> prettyLayout spelling
  ]
prettyCheckError (ImplicitCrossesImport fnName importedName) =
  [ "This @export"
  , ""
  , "  " <> quotedName (getName fnName)
  , ""
  , "reaches"
  , ""
  , "  " <> quotedName importedName
  , ""
  , "which is in an imported module and involves a section input -- it either is"
  , "one, or it reads one."
  , ""
  , "Section inputs do not cross an IMPORT: such an input would not appear in this"
  , "export's schema, a value sent under its name would be accepted and then"
  , "ignored, and there is no way to deliver one to the imported module at all. So"
  , "a request that validates here can still fail when it runs, which is why this"
  , "is refused rather than answered."
  , ""
  , "Give the imported rule an ordinary GIVEN parameter instead of a section"
  , "GIVEN, or move what this export needs into this module."
  ]
prettyCheckError (RestatedSectionBinder n)                 =
  [ "A section GIVEN already binds"
  , ""
  , "  " <> quotedName n
  , ""
  , "so this GIVEN would give one name two inputs. Delete it: the section's"
  , "value flows into this definition on its own."
  , ""
  , "If a different value is meant here, give this one another name, or"
  , "write the variation at the call:"
  , ""
  , "  <callee> WITH " <> prettyLayout n <> " IS <value>"
  ]
prettyCheckError (JsonDecodeAtTypeParameter _ target params) =
  [ "JSONDECODE turns JSON text into a value of the type its result is used as."
  , "Here that type is"
  , ""
  , "  " <> prettyTypeForDisplay target
  , ""
  , case (target, params) of
      (TyApp _ n [], [p]) | getUnique n == getUnique p -> "which is a type given with"
      (_, [_]) -> "which mentions a type given with"
      _ -> "which mentions types given with"
  , ""
  ]
  <> typeParameterLines params <>
  [ ""
  , "A type given that way can be a different type each time the rule it belongs"
  , "to is used, and when the rules run nothing says which type it is. So this"
  , "JSONDECODE has nothing to go by: a JSON object would not become a record,"
  , "and a string would not become one of the choices of an IS ONE OF type."
  , ""
  , "Decode the JSON where its type is written down instead, for example in a"
  , "rule with"
  , ""
  , "  GIVETH AN EITHER STRING <the type you expect>"
  , ""
  , "and hand the decoded value on as an input."
  ]
prettyCheckError (JsonDecodeWithoutType _ ty) = case ty of
  Fun {} ->
    [ "This hands JSONDECODE on, to be used on texts later, and nothing says which type it will decode into."
    , ""
    , "Write the type you expect where the decoded values end up. For a record called"
    , "Point, in a rule that decodes a list of texts:"
    , ""
    , "  GIVETH A LIST OF EITHER STRING Point"
    , "  `the points` MEANS map JSONDECODE `the texts`"
    , ""
    , "or, to give the decoder a name of its own:"
    , ""
    , "  GIVETH A FUNCTION FROM STRING TO EITHER STRING Point"
    , "  `decode a point` MEANS JSONDECODE"
    ]
  _ ->
    [ "JSONDECODE turns JSON text into a value of the type its result is used as, and nothing here says which type that is."
    , ""
    , "Write the type you expect, in the rule that holds the decode. For a record"
    , "called Point:"
    , ""
    , "  GIVETH AN EITHER STRING Point"
    , "  `the point` MEANS JSONDECODE \"{\\\"x\\\": 1, \\\"y\\\": 2}\""
    , ""
    , "A record cannot be built from a JSON object, nor one of the choices of an"
    , "IS ONE OF type from a string, unless the type is known; the same line is"
    , "asked for a number, a text or a list, so that every decode says what it reads."
    ]
prettyCheckError (JsonDecodePassedAtTypeParameter _ fnType params rewrite) =
  [ "This hands JSONDECODE on, to be used on a text later, at the type"
  , ""
  , "  " <> prettyTypeForDisplay fnType
  , ""
  , case params of
      [_] -> "which mentions a type given with"
      _ -> "which mentions types given with"
  , ""
  ]
  <> typeParameterLines params <>
  [ ""
  , "Used on a text where the type to decode into is written down, it works."
  , ""
  , "Handed on again to a rule that works for any type, such as map, it does"
  , "not: nothing there says which type is meant, so a JSON object would not"
  , "become a record, and a string would not become one of the choices of an"
  , "IS ONE OF type."
  , ""
  , "L4 cannot tell here which of the two will happen, so it refuses this."
  ]
  <> case rewrite of
    Just (d, grng, gty) ->
      [ "Write the type you expect in place of " <> parameterList params <> ", in the GIVETH of"
      , prettyLayout (getName d) <> maybe "" (\ rng -> ", on line " <> Text.pack (show rng.start.line)) grng <> ":"
      , ""
      , "  GIVETH " <> withTypesYouExpect params gty
      ]
    Nothing ->
      [ "Write the type you expect in place of " <> parameterList params <> " where JSONDECODE"
      , "is handed on, for example in a rule with"
      , ""
      , "  GIVETH " <> withTypesYouExpect params fnType
      ]
prettyCheckError (MisattachedSectionGiven n mSection)       =
  [ "This GIVEN starts at column 1, so it is the signature of the declaration"
  , "below it -- and that declaration never uses"
  , ""
  , "  " <> quotedName n
  , ""
  , "If " <> quotedName n <> " was meant as an input for the whole of"
  , ""
  , "  " <> maybe "this section" (("\167 " <>) . prettyLayout) mSection
  , ""
  , "indent the GIVEN so that it starts past the \167 of the heading:"
  , ""
  , "  \167 <heading>"
  , "      GIVEN " <> prettyLayout n <> " IS A <type>"
  ]
prettyCheckError (OpenedFieldCollisionAtRead c)              =
  [ headline <> " of this " <> siteWord c.site <> " have a field named"
  , ""
  , "  " <> quotedName c.fieldRead
  , ""
  , "so on its own the name could belong to " <> either' <> ":"
  , ""
  ] ++ map row c.binders ++
  [ ""
  , "Write the one you mean with its input in front, as shown."
  ]
  where
    two = length c.binders == 2
    headline = if two then "Two inputs" else "Several inputs"
    either' = if two then "either" else "any of them"
    projections = [ openedProjection c.fieldRead b | b <- c.binders ]
    width = maximum (0 : map Text.length projections)
    row b =
      let proj = openedProjection c.fieldRead b
      in "  " <> proj <> Text.replicate (width - Text.length proj + 5) " "
           <> "(" <> openedBinderDecl b <> ", declared at " <> openedBinderAt b <> ")"
prettyCheckError (OpenedFieldCaptured c)                    =
  [ "This name is a field of the input " <> quotedName c.binder.binderName
      <> ", but here " <> quotedName c.binder.binderName <> " is not that input:"
  , ""
  , "  " <> quotedName c.fieldRead
  , ""
  , "The input is declared at " <> openedBinderAt c.binder <> " (" <> openedBinderDecl c.binder <> ")."
  , "A bare field name stands for " <> openedProjection c.fieldRead c.binder <> ", and a name is looked up where it is written,"
  , "where " <> maybe "something else" (\ r -> "the " <> quotedName c.binder.binderName <> " declared at " <> prettySrcRange r) c.nearer
      <> " answers to it."
  , "So the field of that one would be read, and the input's would not."
  , "Give the two different names."
  ]
prettyCheckError (OpenedFieldCollisionAtOpening c b fields)  =
  [ "This input has " <> (if oneField then "a field name" else "field names")
      <> " that an earlier input of the " <> siteWord c.site <> " also has:"
  , ""
  , "  " <> openedBinderDecl b
  , ""
  , "has " <> (if oneField then "a field named " else "fields named ")
      <> oxford (map quotedName fields) <> ", and so " <> does <> " "
      <> oxford (map earlier earliers) <> "."
  , neither <> " can be read by " <> (if oneField then "its bare name" else "these bare names")
      <> " in this " <> siteWord c.site <> ". Write"
  , ""
  ] ++ [ "  " <> openedProjection f b' | f <- fields, b' <- c.binders ] ++
  [ ""
  , "wherever the body means one of them. (The bare read is at "
      <> prettySrcRangeM (rangeOf c.fieldRead) <> ".)"
  ]
  where
    oneField = length fields == 1
    earliers = takeWhile (/= b) c.binders
    does = if length earliers == 1 then "does" else "do"
    neither = if length c.binders == 2 then "Neither one" else "None of them"
    earlier b' =
      prettyLayout b'.binderName <> " (" <> typeArticle b'.declaredType <> " "
        <> prettyLayout b'.declaredType <> ", declared at " <> openedBinderAt b' <> ")"
prettyCheckError (OutOfScopeError n t)                     =
  [ "I could not find a definition for the identifier"
  , ""
  , "  " <> prettyLayout n
  , ""
  , "which I have inferred to be of type: "
  , ""
  , "  " <> prettyLayout t
  ]
prettyCheckError (NameHasNoValueHere n b why)             =
  [ "The name " <> quotedName n <> " has no value here."
  , ""
  , "The action at " <> prettySrcRangeM (rangeOf b) <> " binds " <> quotedName (getOriginal b) <> " " <> bindsWhen <> ","
  , "and the HENCE that follows it " <> runsWhen <> ", so there is no " <> quotedName n <> " to read."
  , ""
  , "To match any value, write the name in an action here: it is then a new name."
  ]
  where
    (bindsWhen, runsWhen) = case why of
      HeldBackKept  -> ("when somebody does the act", "runs when nobody did it")
      HeldBackGroup -> ("for each member who does the act", "runs once for the whole group")
      HeldBackEndings -> ("when that act ends the part", "can also follow another of the acts in its UNTIL")
prettyCheckError (ActionNameNotUnderHeading n)              =
  [ "I could not find an act or a value called"
  , ""
  , "  " <> prettyLayout n
  , ""
  , "A name with a heading before it says where the thing is defined, so it cannot be"
  , "a new name, which would stand for whatever is done. Check the spelling, and write"
  , "every heading above the definition, from the outermost."
  ]
prettyCheckError (KindError k ts)                          =
  [ "This type is given the wrong number of inputs."
  , "I expected " <> Text.textShow k <> ", but I found " <> Text.textShow (length ts) <> "."
  ]
prettyCheckError (TypeMismatch ec expected given)          =
  prettyTypeMismatch ec expected given
prettyCheckError (DefaultedInputMismatch why rule ec expected given) =
  prettyTypeMismatch ec expected given
  ++
  [ ""
  , quotedName (getActual rule) <> " states no type for this input, so " <> why
  ]
prettyCheckError (InconsistentNameInSignature n Nothing)   =
  [ "The names in a type signature must match those in the definition."
  , ""
  , "However, this name " <> quotedName n <> " appears in the signature"
  , "and not in the definition."
  ]
prettyCheckError (InconsistentNameInSignature n (Just n')) =
  [ "The names in a type signature must match those in the definition."
  , ""
  , "However, this name " <> quotedName n <> " appears in the signature,"
  , "and the corresponding name in the definition is"
  , ""
  , "  " <> prettyNameWithRange n'
  ]
prettyCheckError (InconsistentNameInAppForm n Nothing)     =
  [ "The names in a definition must match those in the type signature."
  , ""
  , "However, this name " <> quotedName n <> " appears in the definition"
  , "and not in the type signature."
  ]
prettyCheckError (InconsistentNameInAppForm n (Just n'))   =
  [ "The names in a definition must match those in the type signature."
  , ""
  , "However, this name " <> quotedName n <> " appears in the definition"
  , "and the corresponding name in the type signature is"
  , ""
  , "  " <> prettyNameWithRange n'
  ]
prettyCheckError (DefinitionInMixfixForm _ rule stray) =
  [ "This definition is written the way the rule"
  , ""
  , "  " <> rule
  , ""
  , "is written, but " <> rawNameToText (rawName stray) <> " is not an input its GIVEN names, so it is read as a rule of its own."
  , "A rule written that way is one definition, with no cases of its own."
  , "To treat some input differently, write the rule once and tell the cases apart inside it with CONSIDER."
  ]
prettyCheckError (ClauseInMixfixForm _ rule) =
  [ "This clause is written the way a rule with a word between its inputs is written, like this one:"
  , ""
  , "  " <> rule
  , ""
  , "A rule written that way is one definition, so it cannot be split into clauses."
  , "Write it once and tell the cases apart inside it with CONSIDER, or write the clauses with a name of their own first, one pattern for each input, as in DECIDE price Red 0 IS ..."
  ]
prettyCheckError (ExportedClausesWithoutGiven _ n) =
  [ quotedName n <> " is published with @export, but its inputs have no names: add a GIVEN that names and types each one." ]
prettyCheckError (ClausePatternCountMismatch _ n patterns inputs) =
  [ "Each clause of " <> quotedName n <> " has " <> counted patterns "pattern"
      <> ", but its GIVEN names " <> counted inputs "input" <> "."
  , "A clause needs one pattern for each input the GIVEN names, in the same order."
  ]
  where
    counted 0 noun = "no " <> noun <> "s"
    counted k noun = Text.textShow k <> " " <> noun <> (if k == 1 then "" else "s")
prettyCheckError (AmbiguousTermError n rs)                 =
  [ "There are multiple definitions for the identifier"
  , ""
  , "  " <> prettyLayout n
  , ""
  , "and I do not have sufficient information to make a choice between them."
  , "The options are:"
  , ""
  ] ++ map (\ (r, t) -> "  " <> prettyResolvedWithRange r <> " of type " <> prettyLayout t) rs
prettyCheckError (AmbiguousTypeError n rs)                 =
  ["There are multiple definitions for the identifier"
  , ""
  , "  " <> prettyLayout n
  , ""
  , "and I do not have sufficient information to make a choice between them."
  , "The options are:"
  , ""
  ] ++ map (\ (r, k) -> "  " <> prettyResolvedWithRange r <> " of arity " <> Text.pack (show k)) rs
prettyCheckError (AmbiguousOperatorError opName)                 =
  ["There are multiple valid types for the operator"
  , ""
  , "  " <> opName
  , ""
  , "in this context and I do not have sufficient information to make a choice between them."
  ] -- TODO(mangoiv): maybe we can do better here by providing the types that are available?
    -- I don't see how to make this not ad-hoc, though.
prettyCheckError InternalAmbiguityError                    =
  [ "I've encountered an internal ambiguity error."
  , "This means I have encountered a name ambiguity at a position where"
  , "I did not expect this to be possible. This is an error in this system"
  , "and should be reported as a bug."
  ]
prettyCheckError (NonDistinctError ndc nns)                  =
  prettyNonDistinctContext ndc ++
  [ ""
  , "But the following names have multiple occurrences:"
  , ""
  ] ++ map prettyNameWithRange (concat nns)
prettyCheckError (IncorrectArgsNumberApp r expected given withDefault others) =
  [ "The function"
  , ""
  , "  " <> prettyResolvedWithRange r
  , ""
  , "expects " <> prettyCount expected "input" <> ","
  , "but here it is given " <> prettyCount given "input" <> "."
  ] ++ withFormHint
  where
    -- An input with a TYPICALLY default can be left out only of a call that
    -- names its inputs; a call by position gives all of them. Said only when
    -- the callee declares such a default, and shown with the callee's own
    -- input names.
    withFormHint = case withDefault of
      [] -> []
      _  ->
        [ ""
        , "An input that has a TYPICALLY default can be left out of a call that names its inputs,"
        , "but not of a call that gives its inputs by position. "
            <> ( if null others
                   then "To give only some of the inputs, name them, as in"
                   else "To leave " <> oxford withDefault
                          <> (if length withDefault == 1 then " to its default" else " to their defaults")
                          <> ", write" )
        , ""
        , "  " <> prettyLayout r <> " WITH " <> Text.intercalate ", " [ n <> " IS <value>" | n <- shown ]
        ]
    shown = if null others then take 1 withDefault else others
prettyCheckError (IllegalApp r t n)                          =
  [ "You are giving " <> prettyCount n "input" <> " to"
  , ""
  , "  " <> prettyResolvedWithRange r <> " of type " <> prettyLayout t
  , ""
  , "but it is not a function, so it takes none."
  ]
prettyCheckError (IllegalAppNamed r t)                       =
  [ "You are giving named inputs to"
  , ""
  , "  " <> prettyResolvedWithRange r <> " of type " <> prettyLayout t
  , ""
  , "but it is not a function, so it takes none."
  ]
prettyCheckError (IncompleteAppNamed r onts)               =
  [ "In this use of"
  , ""
  , "  " <> prettyResolvedWithRange r
  , ""
  , "you have not supplied these inputs:"
  , ""
  ] ++ map (\ ont -> "  " <> prettyOptionallyNamedType ont) onts
prettyCheckError (IncompleteWithal r ofts)                 =
  [ "WITHAL takes the default of every field, but these fields of"
  , ""
  , "  " <> prettyResolvedWithRange r
  , ""
  , "have none:"
  , ""
  ] ++ map (\ (ont, _) -> "  " <> prettyOptionallyNamedType ont) ofts
  ++ case [ ont | (ont, False) <- ofts ] of
    -- every one of them can be given a default: say so, and the way around it
    [] ->
      [ ""
      , "Build the record with WITH and name them."
      ]
    -- some cannot: a default is a fixed value, so offering one would send the
    -- author somewhere that cannot work
    cannot ->
      [ ""
      , "A default has to be a fixed value written out: a number, a string, TRUE,"
      , "FALSE, NOTHING or a constructor of an enumeration. These fields hold"
      , "something else, so they cannot have one:"
      , ""
      ] ++ map (\ ont -> "  " <> prettyOptionallyNamedType ont) cannot
      ++
      [ ""
      , "So build the record with WITH and name the fields that have none."
      ]
prettyCheckError (IllegalWithal r why)                     =
  [ "WITHAL builds a record with the default of every field, but"
  , ""
  , "  " <> prettyResolvedWithRange r
  , ""
  ] ++ case why of
    WithalOnRule False ->
      [ "is not a record: it is a rule, or a field of one. To use a rule and leave"
      , "some of its inputs to their defaults, name the other inputs with WITH."
      ]
    WithalOnRule True ->
      [ "is not a record: it is a rule, and every one of its inputs has a TYPICALLY"
      , "default. A call that names its inputs has to name at least one of them, so"
      , "there is no way to leave all of them to their defaults: name one input, and"
      , "give it the value its default already is."
      ]
    WithalOnPlainAlternative ->
      [ "is one of the alternatives of a type declared with ONE OF, not a record."
      , "It has no fields to take defaults for, so write just its name."
      ]
    WithalOverloaded ->
      [ "has more than one definition here, and WITHAL names no field that could"
      , "tell them apart. Rename one of them, or build the record with WITH and"
      , "name its fields."
      ]
-- A '#CHECK' over a polymorphic term carries residual inference variables,
-- and the raw layout prints them as the checker's gensyms (@a24@) — not a name
-- in any scope, and different after every edit. Render for display instead:
-- stable @a@, @b@, … by order of first appearance, exactly as hover does.
prettyCheckError (CheckInfo t _)                           = [prettyTypeForDisplay t]
prettyCheckError (IllegalTypeInKindSignature t)            =
  [ "In the signature of a type declaration, every input must be of type"
  , ""
  , "  TYPE"
  , ""
  , "but this one has type"
  , ""
  , "  " <> prettyLayout t
  ]
prettyCheckError (MissingEntityInfo r)                     =
  [ "I've encountered a resolved name that has no additional information"
  , "stored for it:"
  , ""
  , "  " <> prettyLayout r
  , ""
  , "This is an error in this system and should be reported as a bug."
  ]
prettyCheckError (RuleLeavesTypesOut n noGiveth untyped) =
  [ "The rule " <> quotedName n
      <> maybe "" (\ rng -> " (line " <> Text.pack (show rng.start.line) <> ")") (rangeOf n)
      <> " works for any type, because its GIVEN says IS A TYPE,"
  , "and a rule that works for any type must write all its types."
  , ""
  , "These are missing:"
  , ""
  ]
  <> [ "  the type of its result: write GIVETH A <type> after the GIVEN" | noGiveth ]
  <> [ "  the type of the input " <> quotedName i <> ": write " <> prettyLayout i <> " IS A <type> in the GIVEN"
     | i <- untyped ]
  <>
  [ ""
  , "Write the missing type. Such a rule is called at a different type each time,"
  , "and L4 can check those calls only against the types the rule writes."
  ]
prettyCheckError (UntypedRuleBoundToTypeVariable rules tv) =
  [ case rules of
      [_] -> "A rule that leaves some of its types out was used, directly or through another rule,"
      _   -> "Rules that leave some of their types out were used, directly or through other rules,"
  , "inside a rule that works for any type. That fixed " <> pronoun <> " type to " <> quotedName (getOriginal tv)
      <> ", a type that exists only inside that rule" <> writtenAt (rangeOf (getOriginal tv)) <> ":"
  , ""
  ]
  <> [ "  " <> prettyResolvedWithRange r | (r, _) <- rules ] <>
  [ ""
  , case rules of
      [_] -> "So it cannot be used anywhere else."
      _   -> "So they cannot be used anywhere else."
  ]
  -- A fixed type cannot mend it: the rule was fixed to the type variable
  -- because a rule that works for any type passes it a value of that type, so
  -- only a type parameter of its own fits that call (decided by Claude
  -- 2026-12-26, pending Meng's review).
  <> [ "Give " <> oxford (named ordinary) <> " a type parameter of " <> pronoun <> " own and write all " <> pronoun <> " types:"
       <> " GIVEN a IS A TYPE, the type of each input, and GIVETH with the type of the result."
     | not (null ordinary) ]
  <> [ "Give " <> oxford (named assumes) <> (case assumes of { [_] -> " (an ASSUME)"; _ -> " (ASSUMEs)" })
       <> " a type parameter of " <> pronoun <> " own and write all " <> pronoun <> " types: GIVEN a IS A TYPE, the type of each input, and GIVETH."
     | not (null assumes) ]
  <> [ "If " <> (case rules of { [_] -> "it is"; _ -> "they are" }) <> " meant for one type only, the call inside the rule that works for any type is the mistake."
     ]
  where
    pronoun = case rules of { [_] -> "its"; _ -> "their" }
    ordinary = [ r | (r, False) <- rules ]
    assumes  = [ r | (r, True) <- rules ]
    named rs = [ quotedName (getOriginal r) | r <- rs ]
    writtenAt = \ case
      Nothing -> ""
      Just rng -> " (written at " <> prettySrcRange rng <> ")"
prettyCheckError (DesugarAnnoRewritingError context errorInfo) =
  [ "I could not attach this expression's original text to its parts:"
  , ""
  , "  " <> prettyLayout context
  , ""
  , "Its annotation has " <> Text.textShow (errorInfo.got) <> " holes where "
      <> Text.textShow (errorInfo.expected) <> " were needed."
  , "This is an error in this system and should be reported as a bug."
  ]
prettyCheckError (CheckWarning warning) = prettyCheckWarning warning
prettyCheckError (NonassertableOnNonDefinition what mname _) =
  [ "@nonassertable marks a named step, a definition written with MEANS or DECIDE, as one a request may not assert."
  , "Here it is on " <> maybe what (\ n -> "`" <> n <> "`, " <> what) mname <> ", " <> why
  ]
 where
  -- An input is what a request supplies, so "cannot be asserted" would read
  -- as though it were already closed; say what the request does with it,
  -- and where the mark would have to go to close the definition instead.
  why
    | what == "an input" = "which the request supplies. A mark closes a whole definition: to close the one that reads this input, put the mark on a line of its own above that definition's GIVEN; otherwise remove it."
    | otherwise = "which cannot be asserted in any case; move it above the definition it is meant for, or remove it."
prettyCheckError (EndsBecauseOnNonDefinition what mname _) =
  [ "@ends-because goes on a definition, a rule written with MEANS or DECIDE, whose author vouches that the rule's uses of itself come to an end."
  , "Here it is on " <> maybe what (\ n -> "`" <> n <> "`, " <> what) mname <> ", " <> why
  ]
 where
  -- An input is what a caller supplies, so say that the mark speaks for a
  -- whole definition, and where it would have to go to speak for the one that
  -- reads this input.
  why
    | what == "an input" = "which is not a definition. A mark speaks for a whole definition, not for one of its inputs: to speak for the definition that reads this input, put the mark on a line of its own above that definition's GIVEN; otherwise remove it."
    | otherwise = "which is not a definition; move it above the definition it is meant for, or remove it."
prettyCheckError (EndsBecauseNoted n) = cycleNoteText n
prettyCheckError (ImportUnderHeading modName mimport mheading) =
  [ "An IMPORT must stand before the first § heading of the file, and this one, IMPORT " <> modName <> ", stands below one, so it is not read."
  , "The module " <> modName <> " is not looked for, and none of its names come in."
  , "Move this IMPORT"
      <> maybe "" (\ l -> " (line " <> Text.textShow l <> ")") (lineOf mimport)
      <> " to above the first § heading"
      <> maybe "" (\ l -> ", which is on line " <> Text.textShow l) (lineOf mheading)
      <> ", or delete it if that module is already imported there."
  ]
 where
  lineOf = fmap (\ r -> r.start.line)
prettyCheckError (EndsBecauseNeedsReason mname _) =
  [ "@ends-because needs a reason after it, on the same line." <> maybe "" (\ n -> " Here it has none, above `" <> n <> "`.") mname
  , "The reason is what a reader checks: a mark that says the calls end without saying why gives the reader nothing to check, so it is not accepted."
  , "Write the reason after the mark, for example: @ends-because each step moves one day nearer the end date, and the end date is fixed"
  ]
prettyCheckError (FixityAnnotationMalformed _ raw) =
  [ "I could not parse this fixity annotation:"
  , ""
  , "  " <> Text.strip raw
  , ""
  , "A fixity annotation is @infixl, @infixr or @infix followed by a single"
  , "priority between 1 and 9, for example: @infixl 6"
  ]
prettyCheckError (FixityConflict op fixities) =
  [ "The operator " <> quotedName (MkName emptyAnno op) <> " has conflicting fixity declarations visible here:"
  , ""
  ]
  <> map (("  " <>) . prettyFixityDecl) fixities
  <> [ ""
  , "so I cannot re-associate this operator chain. Parenthesize the"
  , "expression, or make the declarations agree."
  ]
prettyCheckError (FixityReassociationClash _ (opL, prioL, dirL) (opR, prioR, dirR)) =
  [ "I cannot group this operator chain without parentheses:"
  , ""
  , "  " <> quotedName (MkName emptyAnno opL) <> " is declared " <> prettyFixityDecl (prioL, dirL)
  , "  " <> quotedName (MkName emptyAnno opR) <> " is declared " <> prettyFixityDecl (prioR, dirR)
  , ""
  , "Operators of equal priority can only be chained when they associate"
  , "in the same direction (@infixl with @infixl, or @infixr with @infixr)."
  , "Use explicit parentheses."
  ]
prettyCheckError (AmbiguousPhrase one other) =
  [ "This can be read in more than one way, such as"
  , ""
  , "  " <> one
  , "  " <> other
  , ""
  , "Add brackets to say which is meant."
  ]
prettyCheckError (UnreadablePhrase [] _) =
  [ "I cannot read this. Items written in a row are read as a call,"
  , "but neither of the first two items here is a function."
  ]
prettyCheckError (UnreadablePhrase rules hidden) =
  [ "I cannot read this as a call of"
  , ""
  ] <> map (\ r -> "  " <> rawNameToText r) rules <>
  [ ""
  , "Check that the words are in that order, and that every input is there."
  ] <> concatMap hiddenNote hidden
  where
    hiddenNote w =
      [ "Here " <> quoted w <> " is a name defined nearer than the rule, which hides the rule, as "
          <> quoted w <> " is its first word. Rename that name to call the rule here."
      ]
    quoted w = "`" <> rawNameToText w <> "`"
prettyCheckError (CyclicTypeSynonyms cycleSyns) =
  [ "Circular dependency detected between type synonyms:"
  , ""
  ] ++ map (\ n -> "  " <> quotedName n) cycleSyns ++
  [ ""
  , "A type synonym must not refer to itself, directly or via other"
  , "synonyms, because it could then never be fully expanded."
  ]
prettyCheckError (SynonymExpansionLimit limit syn) =
  [ "I stopped following type synonyms at " <> quotedName (getName syn) <> "."
  , ""
  , "To compare two types I replace a type synonym by the type it stands for,"
  , "and I give up after " <> Text.pack (show limit) <> " replacements in a row. Here a chain of synonyms,"
  , "each defined as the next, is longer than that."
  , ""
  , "The types were not found to differ. Declare the first synonym in the chain"
  , "as the type it finally stands for, to shorten the chain."
  ]
prettyCheckError (CyclicComputedFields _recName cycleFlds) =
  [ "Circular dependency detected between computed fields:"
  , ""
  ] ++ map (\ n -> "  " <> quotedName n) cycleFlds ++
  [ ""
  , "Computed fields cannot depend on each other in a cycle."
  , "Break the cycle by making one of these a stored field"
  , "or restructuring the dependencies."
  ]
prettyCheckError (UpdateHeadNotRecord t) =
  [ "BUT WITH copies a record, so the value before it has to be of a record"
  , "type. This one has type"
  , ""
  , "  " <> prettyLayout t
  , ""
  , "BUT WITH needs a type with one set of fields to copy. A type declared"
  , "IS ONE OF with several alternatives, or with an alternative that has no"
  , "fields, does not have one."
  ]
prettyCheckError (UpdateHeadTypeUnknown _) =
  [ "I cannot tell which record BUT WITH should copy here, because the"
  , "type of the value before it is not known yet."
  , ""
  , "Give the value a type: write IS A ... after its name in the GIVEN,"
  , "or write a GIVETH on the definition it comes from."
  ]
prettyCheckError (LetOverSectionInput name) =
  [ "This LET gives " <> quotedName name <> " a value of its own, but " <> quotedName name <> " is also an input of a section of this file."
  , "A LET does not reach the rules that this rule calls: they still read the section's " <> quotedName name <> ", so the two would be used side by side with different values."
  , ""
  , "To work out a rule that is called here with another value of " <> quotedName name <> ", write it with WITH at the call:"
  , ""
  , "  `the rule` WITH " <> quotedName name <> " IS ..."
  , ""
  , "If that rule has inputs of its own, give them by name in the same WITH."
  , ""
  , "Or give the LET a name that is not an input of a section."
  ]
prettyCheckError (LetOverFileDefinition name) =
  [ "This LET gives " <> quotedName name <> " a value of its own, but " <> quotedName name <> " is also a rule or an ASSUME that this file defines."
  , "A LET does not reach the rules that this rule calls: they still read the file's " <> quotedName name <> ", so the two would be used side by side with different values."
  , ""
  , "Give the LET a name that the file does not define."
  , ""
  , "A call can give another value, with WITH, only to an input. It cannot give one to a rule or an ASSUME."
  ]
prettyCheckError (DuplicateNamedInput name isField) =
  [ "The " <> (if isField then "field " else "input ") <> quotedName name <> " is given twice in this WITH."
  , "Remove one of them: " <> (if isField then "a field" else "an input") <> " can be given one value in a call, and L4 cannot tell which of the two you meant."
  ]
prettyCheckError (DuplicateUpdateField fieldName) =
  [ "The field " <> quotedName fieldName <> " is given twice in this BUT WITH."
  , "Remove one of them: a field can only be updated once."
  ]
prettyCheckError (UpdateNeedsBrackets UpdateListInFieldValue _) =
  [ "This BUT WITH is inside the value of a field, and it separates its own"
  , "fields with commas. A comma here could be read as part of this BUT WITH"
  , "or as part of the list around it."
  , ""
  , "Put the BUT WITH and its fields in brackets:"
  , ""
  , "  (… BUT WITH a IS 1, b IS 2)"
  ]
prettyCheckError (UpdateNeedsBrackets RecordListInUpdateValue _) =
  [ "This WITH is inside the value of a field of a BUT WITH, and it separates"
  , "its fields with commas. A comma here could be read as part of this WITH"
  , "or as part of the BUT WITH around it."
  , ""
  , "Put brackets around the record, closing them after the last field that"
  , "belongs to it:"
  , ""
  , "  (… WITH a IS 1, b IS 2)"
  ]
prettyCheckError (UpdateNeedsBrackets UpdateAfterOf _) =
  [ "This BUT WITH is one of the inputs listed after OF, so it could be read"
  , "as changing that input or as changing what the whole call gives back."
  , ""
  , "Put brackets around the one you mean. To change the input:"
  , ""
  , "  f OF a, (b BUT WITH …)"
  , ""
  , "To change what the call gives back:"
  , ""
  , "  (f OF a, b) BUT WITH …"
  ]
prettyCheckError (SuppliedComputedField fieldName) =
  [ "The field " <> quotedName fieldName <> " is a computed field"
  , "and cannot be given a value here."
  , ""
  , "A computed field is derived from its MEANS expression every time the"
  , "record is built or updated, so there is nothing to supply."
  , "Remove this field."
  ]
prettyCheckError (TypicallyValueNotALiteral n) =
  [ "The TYPICALLY value for " <> quotedName n <> " must be a literal:"
  , "a number, a string, or a nullary constructor such as TRUE, FALSE or NOTHING."
  , "TYPICALLY has been removed from L4, so write none. If the usual value needs an expression:"
  , "for an input, declare it IS A MAYBE …, and read it with a CONSIDER whose"
  , "WHEN NOTHING branch is the expression; for a field, write the expression"
  , "where the record is built."
  ]
prettyCheckError (TypicallyRequiresType n) =
  [ quotedName n <> " has a TYPICALLY default but no explicit type."
  , "TYPICALLY has been removed from L4: delete the clause."
  ]
prettyCheckError (TypicallyOnComputedField n) =
  [ quotedName n <> " is a computed field (it has a MEANS clause), so its value always comes"
  , "from the MEANS expression, so a TYPICALLY default would never have been used."
  , "TYPICALLY has been removed from L4: delete the clause."
  ]
prettyCheckError (MeansOnAlternativeField con fld) =
  [ quotedName fld <> " is a field of the alternative " <> quotedName con <> " and has a MEANS clause,"
  , "but only the fields of a record can be computed. An alternative's fields are"
  , "given when the alternative is built, so the MEANS would never be used."
  , "Remove the MEANS, or give the alternative a field whose type is a record"
  , "that computes it."
  ]
-- Four lines each, no more: what was removed and what to write instead, where
-- the clause stood, and the manual page that says the rest (a file with a
-- hundred defaulted fields would otherwise print thousands of lines). The
-- wording is decided by Claude 2026-12-26, pending Meng's review.
prettyCheckError (TypicallyRemoved info) =
  [ "TYPICALLY has been removed from L4. Write the usual value in the rule instead, or require the input."
  , gave
  , instead
  , defaultsWithoutTypicallyUrl
  ]
  where
    field = quotedName info.name
    standardValue = " the standard value " <> info.value <> "."
    ofOwner = maybe "" (\ r -> " of " <> quotedName r) info.owner
    gave = case info.site of
      TypicallyOnInput        -> "This one gave the input " <> field <> ofOwner <> standardValue
      TypicallyOnSectionInput -> "This one gave the section input " <> field <> standardValue
      TypicallyOnLambdaInput  -> "This one gave the input " <> field <> " of a function" <> standardValue
      TypicallyOnRecordField  -> "This one gave the field " <> field <> ofOwner <> standardValue
      TypicallyOnPayloadField -> "This one gave the field " <> field <> ofOwner <> standardValue
      TypicallyOnAssume       -> "This one gave the assumed term " <> field <> standardValue
    instead = case info.site of
      TypicallyOnInput        -> inputAdvice
      TypicallyOnLambdaInput  -> inputAdvice
      TypicallyOnSectionInput ->
        "A heading can no longer give a value that a call may override. Write it as a plain definition (name MEANS <value>), which no call can override; or make it an input of each rule that needs it: declare it in that rule's GIVEN (a rule written with DECIDE also names it in its head), and pass it at each call."
      TypicallyOnRecordField  -> fieldAdvice
      TypicallyOnPayloadField -> fieldAdvice
      TypicallyOnAssume ->
        "Delete the clause: a run never took an ASSUME's default as the fact's value, so no answer changes. To give a fact a usual value, make it an input of the rule that needs it and write the usual value in the rule, as the first line says."
    inputAdvice =
      "Take the input as MAYBE and write the usual value in the rule with a CONSIDER that has a WHEN NOTHING THEN <value> branch and a WHEN JUST v THEN v branch, each on its own line (the page has one); every call then passes JUST <value> or NOTHING. Or delete the clause and let every caller give a value."
    fieldAdvice =
      "Delete the clause and write the field wherever a value of this type is built, including where it was left to the default (Type WITH field IS value, other IS value); a record that leaves a field out is refused."
prettyCheckError (WithalRemoved info) =
  [ "WITHAL has been removed from L4. Write out every field of the record instead."
  , "This one built " <> quotedName info.name <> " from the standard value of every field."
  , "Write every field of the record out (Type WITH field IS value, other IS value) where WITHAL stood."
  , defaultsWithoutTypicallyUrl
  ]
prettyCheckError (TypicallyOnTypeVariable n) =
  [ quotedName n <> " is a type, which cannot carry a default value."
  , "TYPICALLY has been removed from L4: delete the clause."
  ]
prettyCheckError (ExportAssumeArityInput fnName paramName arity) =
  [ "The @export rule " <> quotedName (getActual fnName)
      <> " reads " <> quotedName (getActual paramName)
      <> ", which is assumed and takes " <> inputCount <> " of its own."
  , "A published rule's inputs travel as JSON, which can carry a value but not a\
    \ rule, so an assumed rule with inputs of its own can never be supplied — every\
    \ request would stop on it."
  , "Give " <> quotedName (getActual paramName)
      <> " a definition (DECIDE or MEANS), or take what it is asked about as an\
         \ ordinary input of " <> quotedName (getActual fnName)
      <> ", or remove the @export."
  ]
 where
  inputCount
    | arity == 1 = "1 input"
    | otherwise  = Text.pack (show arity) <> " inputs"
prettyCheckError (ExportAssumeUntyped fnName assumed site) =
  case site of
    AssumedInThisFile ->
      [ opening <> "."
      , "A request has to supply it, and nothing says what kind of value to send."
      , "Write its type. ASSUME is being retired, so say it with a GIVEN indented under"
      , "the heading of the section whose rules read it (add a § heading if the file has none):"
      , ""
      , "  § <heading>"
      , "      GIVEN " <> prettyLayout assumed <> " IS A <type>"
      , ""
      , "Until you move it, the type can go on the ASSUME itself:"
      , ""
      , "  ASSUME " <> prettyLayout assumed <> " IS A <type>"
      ]
    AssumedInImportedFile ->
      [ opening <> " in an imported file:"
      , ""
      , "  " <> prettyNameWithRange assumed
      , ""
      , "A request cannot supply a name that an imported file assumes, even one with a type."
      , "Give it a definition there, or make it an input, with its type, of "
          <> quotedName (getActual fnName) <> " and of each rule that reads it:"
      , ""
      , "  GIVEN " <> prettyLayout assumed <> " IS A <type>"
      ]
    AssumedRuleInImportedFile ->
      [ opening <> " in an imported file:"
      , ""
      , "  " <> prettyNameWithRange assumed
      , ""
      , quotedName assumed <> " takes inputs of its own, so it is a rule, and a request carries values, not rules."
      , "Give it a definition there (DECIDE or MEANS), or take what it is asked about as an"
      , "ordinary input of " <> quotedName (getActual fnName) <> "."
      ]
 where
  opening =
    "The @export rule " <> quotedName (getActual fnName)
      <> " reads " <> quotedName assumed
      <> ", which is assumed with no type written"
prettyCheckError (ExportAssumeNameClash fnName paramName) =
  [ "The @export function " <> quotedName (getActual fnName)
      <> " has a GIVEN input " <> quotedName (getActual paramName)
      <> " with the same name as an ASSUME it reads."
  , "Both would be one input field, so a request could not supply them separately."
  , "Rename the input or the ASSUME."
  ]
prettyCheckError (FractionalTraceStamp stamp _) =
  -- 'prettyRatioExact', not 'prettyRatio': the latter goes through Double, and a
  -- stamp such as 2.0000000000000000001 would be printed as "2.0"
  [ "This #TRACE has a time stamp of " <> prettyRatioExact stamp <> ", which is not a whole number."
  , "`l4 run` uses it as written."
  , "`l4 explore` does not read it: from a #TRACE it takes only the contract and where it starts."
  , "By default it tries whole instants; `--grid " <> gridStep <> "`, a step that divides this stamp, also tries the multiples of " <> gridStep <> "."
  ]
 where
  -- one over the stamp's denominator, in lowest terms: the coarsest step that
  -- reaches both the stamp and every whole instant, since n/d and every whole
  -- number are multiples of 1/d. A step such as 0.5 does not reach 3.8. A
  -- stamp is a decimal literal, or a percentage of one, so its denominator is
  -- made of 2s and 5s and the step prints exactly.
  gridStep = prettyRatioExact (1 / fromIntegral (denominator stamp))
prettyCheckError (ActionPatternReference n referent) =
  -- Wording ruled by Meng 2026-09-16 (PATTERN-REFERENCE-RULE-SPEC §4 R5): the fact,
  -- the referent, and the one thing to do if a placeholder was meant. Nothing else.
  [ "In this action, " <> quotedName n <> " refers to"
  , ""
  , "  " <> prettyNameWithRange referent
  , ""
  , "If you wanted a placeholder variable that matches any value, choose a name not already taken."
  ]
prettyCheckError (ActionPatternNotComparable e t) =
  [ "This pins a value that cannot be compared."
  , ""
  , "  " <> prettyLayout e <> case e of
      App _ r [] -> definedAt (rangeOf (getOriginal r))
      _          -> ""
  , ""
  , "is of type"
  , ""
  , "  " <> prettyLayout t
  , ""
  , "An action written with a value in it accepts only events carrying that"
  , "same value, which means comparing the two. Two functions cannot be"
  , "compared, so no event could ever match this one."
  , ""
  , "Pin something that can be compared, or -- if you meant a name that stands"
  , "for anything here -- give it a spelling nothing else is using."
  ]
prettyCheckError (ActionPatternNotComparableHolds e t) =
  [ "This pins a value that cannot be compared."
  , ""
  , "  " <> prettyLayout e <> case e of
      App _ r [] -> definedAt (rangeOf (getOriginal r))
      _          -> ""
  , ""
  , "is of type"
  , ""
  , "  " <> prettyLayout t
  , ""
  , "which holds a function. An action written with a value in it accepts only"
  , "events carrying that same value, which means comparing the two, and a"
  , "function cannot be compared, so no event could ever match this one."
  , ""
  , "Pin something that can be compared, or -- if you meant a name that stands"
  , "for anything here -- give it a spelling nothing else is using."
  ]
prettyCheckError (ActionPatternNotComparableSlot e t) =
  [ "This pins a value that cannot be compared."
  , ""
  , "  " <> prettyLayout e <> case e of
      App _ r [] -> definedAt (rangeOf (getOriginal r))
      _          -> ""
  , ""
  , "is written where the action holds a value of type"
  , ""
  , "  " <> prettyLayout t
  , ""
  , "and a value of that type cannot be compared: it is, or holds, a function."
  , "An action written with a value in it accepts only events carrying that"
  , "same value, which means comparing the two, so no event could ever match"
  , "this one."
  , ""
  , "Pin something that can be compared, or -- if you meant a name that stands"
  , "for anything here -- give it a spelling nothing else is using."
  ]
prettyCheckError (ActionPatternNotComparableNames n fns) =
  [ "This pins a value that cannot be compared."
  , ""
  , "  " <> prettyLayout n
  , ""
  , "names each of these functions, and no function can be compared:"
  , ""
  ] ++ map (\ (o, t) -> "  " <> prettyLayout n <> definedAt (rangeOf o) <> " of type " <> prettyLayout t) fns ++
  [ ""
  , "An action written with a value in it accepts only events carrying that"
  , "same value, which means comparing the two. Two functions cannot be"
  , "compared, so no event could ever match this one."
  , ""
  , "Pin something that can be compared, or -- if you meant a name that stands"
  , "for anything here -- give it a spelling nothing else is using."
  ]
prettyCheckError (EmptyBreachBy _) =
  [ "BREACH BY names an empty list."
  , ""
  , "A breach blames at least one party: give BY a party, or a LIST with"
  , "someone in it, or leave BY out to blame nobody. (A list that is computed"
  , "and turns out empty is refused when the rule runs.)"
  ]
prettyCheckError (BreachByListNeedsPartyType _) =
  [ "BREACH BY names a list, but the rule's party type is not known here."
  , ""
  , "A LIST after BY names several parties, one per element — unless the"
  , "party type is itself that kind of list, in which case it names one party"
  , "whose value is a list. Which of the two is meant is decided by the party"
  , "type, and nothing has fixed it at this point: this BREACH is checked"
  , "before anything says what the rule's party type is. Either"
  , ""
  , "  - give the definition a signature, GIVETH A DEONTIC <party> <action>, or"
  , "  - if this BREACH is the first operand of a RAND or ROR, write the PARTY"
  , "    operand first."
  ]
prettyCheckError (JoinWithoutEvery _) =
  [ "A join line needs an EVERY."
  , ""
  , "A join line says when the continuation of a group's obligation fires —"
  , "ONCE ALL HAVE, when the last of them has acted, or " <> forkWordsText <> ", once per"
  , "member. This rule binds a single PARTY, so there is no group: drop the"
  , "join line, or quantify the subject with EVERY."
  ]
prettyCheckError (ContinuationWithoutJoin _) =
  [ "An EVERY with a HENCE or LEST needs a join line saying when it fires."
  , ""
  , "Write one of"
  , ""
  , "  ONCE ALL HAVE    -- once, when the last of them has acted (the barrier)"
  , "  " <> forkWordsText <> "        -- once per member who acts (the fork)"
  , ""
  , "on its own line between the act's WITHIN and the HENCE or LEST, indented"
  , "past the EVERY. There is no default: the two readings differ, and guessing"
  , "one would silently change the rule."
  ]
prettyCheckError (WhoseWithoutCast v _) =
  [ "WHOSE reads the first word of each line as a FIELD of the cast — but this"
  , "EVERY has no cast to take the fields from: it binds " <> quotedName v <> " over every"
  , "member of the roll, whatever shape each one has."
  , ""
  , "Name the cast:"
  , ""
  , "  EVERY Tenant " <> prettyLayout v <> " IN tenants WHOSE arrears AT LEAST 1000"
  , ""
  , "or write the filter with WHO, where the member is named:"
  , ""
  , "  EVERY " <> prettyLayout v <> " IN tenants WHO " <> prettyLayout v <> "'s arrears AT LEAST 1000"
  ]
prettyCheckError (WhoseNotAField n cast fields) =
  [ "WHOSE reads the first word of each line as a field of the cast, and"
  , ""
  , "  " <> quotedName n <> " is not a field of " <> prettyLayout cast <> "."
  ]
  <> (if null fields
        then [ "", prettyLayout cast <> " has no fields to read." ]
        else [ ""
             , "Its fields are:"
             , ""
             ] <> [ "  " <> prettyLayout f | f <- fields ])
  <> [ ""
     , "Write one of those, or write this line with WHO, where every name is"
     , "spelled out."
     ]
prettyCheckError (WhoseOperandNotBare _) =
  [ "WHOSE reads the FIRST word of each line as a field of the cast, and this"
  , "line does not begin with a word it can read that way."
  , ""
  , "One constraint per line, the field first:"
  , ""
  , "  WHOSE arrears  AT LEAST 1000"
  , "    ... standing EQUALS   \"current\""
  , ""
  , "Anything else — a negation, a call, a parenthesis — is written with WHO,"
  , "where the member is named:"
  , ""
  , "  WHO NOT (t's standing EQUALS \"current\")"
  ]
prettyCheckError (AnchorUnavailable edge a reason) =
  case reason of
    NoEnclosingObligation ->
      [ "OF " <> word <> " names a position in the life of the obligation this one"
      , "is the continuation of — but this obligation is not WRITTEN inside any"
      , "HENCE or LEST: it is at the top level, or defined in a WHERE, and the"
      , "checker cannot see which obligation (if any) it will be attached to."
      , ""
      , "Write the anchored obligation inline, under the HENCE or LEST whose " <> noun
      , "it means, or anchor it to an instant instead: " <> kw <> " d OF <a NUMBER or"
      , "DATE expression>. (OF THE ARMING is allowed here: it is the arming of"
      , "whatever obligation this one is attached to when it runs, or its own"
      , "when there is none, which is where an unanchored " <> kw <> " already counts"
      , "from.)"
      ]
    OnJoinLine ->
      [ "OF " <> word <> " cannot anchor the WITHIN on a join line."
      , ""
      , "A join line's WITHIN is the deadline on the whole group, so it is what"
      , "OF THE DEADLINE would name, and the group's join has not fired when it is"
      , "read. Write the join line's WITHIN as a plain duration (it counts from"
      , "the EVERY's arming), as WITHIN d OF THE ARMING, or as WITHIN d OF an"
      , "instant, a NUMBER or DATE expression."
      ]
    InstantOutsideGuard ->
      [ "THE TIME OF THE ACTION cannot anchor " <> article <> " " <> kw <> "."
      , ""
      , "THE TIME OF THE ACTION is the contract clock inside a PROVIDED guard, not"
      , "a position in the life of an obligation, so nothing can be counted from"
      , "it with OF. Anchor to THE JOIN, THE DEADLINE or THE ARMING, or to an"
      , "instant you compute."
      ]
    JoinUnderLest ->
      [ "OF THE JOIN cannot anchor " <> article <> " " <> kw <> " under LEST."
      , ""
      , "LEST runs because the obligation was NOT completed — its join did not"
      , "fire — so there is no join to count from. (Under a SHANT's LEST there"
      , "is: the act that broke the prohibition.) Under LEST, anchor to"
      , "OF THE DEADLINE (the deadline that was missed), to OF THE ARMING, or to"
      , "an instant; or leave the " <> kw <> " unanchored."
      ]
    EnclosingHasNoDeadline ->
      [ "OF THE DEADLINE names the deadline of the obligation this one is the"
      , "continuation of, but that obligation has no closing edge — no WITHIN or"
      , "BEFORE on its act, and no WITHIN on its join line — so it has no deadline"
      , "to count from."
      , ""
      , "Give the enclosing obligation a WITHIN or a BEFORE, or anchor this one"
      , "elsewhere: OF THE JOIN (under HENCE), OF THE ARMING, or an instant."
      ]
  where
    word = anchorWords a
    kw = edgeWordText edge
    article = case edge of
      EdgeWithin -> "a"
      EdgeAfter  -> "an"
    noun = case a of
      AnchorJoin{}     -> "join"
      AnchorDeadline{} -> "deadline"
      AnchorArming{}   -> "arming"
      AnchorAt{}       -> "anchor"
prettyCheckError (ReadNormRefused reason _) =
  case reason of
    ReadNoInstant ->
      [ "This read of the norm log has no instant to be true at."
      , ""
      , "OUTSTANDING, PERFORMED, EVER FAILED, UNCURED, REPAIRED, EXERCISED, LAPSED,"
      , "VIOLATED and KEPT are true or false as at an instant, and only a PROVIDED"
      , "guard has one: the"
      , "event it is matched against (the time of the action)."
      , ""
      , "Write it in a PROVIDED, or say when it is asked: AS OF <a NUMBER>."
      ]
    ReadWordNotForModal word modal ->
      [ readWordText word <> " cannot be asked of " <> modalNoun modal <> ": it would be \"no\" for every trace."
      , ""
      , "A " <> modalKind modal <> " is asked with " <> orList (map readWordText (readWordsFor modal)) <> "."
      ] <> readWordHint word modal
    ReadMatchesNoSite con ->
      [ "No norm in this module has this modal and the action " <> rawNameToText con <> ","
      , "so this read matches nothing, and its answer would be \"no\" for every trace."
      , ""
      , "Check the spelling of the action and the modal (MUST, MAY, SHANT) against the"
      , "rule it is meant to read. A norm whose action is not written as a constructor"
      , "is taken to match any pattern, so the mistake is not there."
      ]
    ReadArity con fields wild ->
      [ "The pattern writes " <> Text.pack (show wild) <> " _ for the arguments of " <> rawNameToText con <> ","
      , "which has " <> Text.pack (show fields) <> " field" <> (if fields == 1 then "" else "s") <> "."
      , ""
      , "Write one _ for each field: a read matches a norm by the constructor of its"
      , "action, and does not yet compare the arguments."
      ]
prettyCheckError (LifecycleUnavailable p _ reason) =
  case reason of
    NoEnclosingObligation ->
      [ word <> " is the " <> noun <> " of the obligation this expression sits in the HENCE or"
      , "LEST of — but it is not WRITTEN inside any HENCE or LEST: it is at the top"
      , "level, in a top-level rule's WHERE, or in the body of a function, and"
      , "there is no " <> noun <> " there to read."
      , ""
      , "Write it inside the HENCE or LEST whose " <> noun <> " it means. To use it in a"
      , "function or a rule defined elsewhere, pass it as an argument from there:"
      , "HENCE k " <> word <> "."
      ]
    OnJoinLine ->
      [ word <> " cannot be read in the WITHIN on a join line."
      , ""
      , "A join line's WITHIN is the deadline on the whole group, so it is what"
      , "THE DEADLINE would name, and the group's join has not fired when it is"
      , "read. Only THE ARMING (the EVERY's own arming) and other instants can be"
      , "used there."
      ]
    InstantOutsideGuard ->
      [ "THE TIME OF THE ACTION can only be read inside a PROVIDED guard."
      , ""
      , "It is the contract clock at the point the guard is evaluated: the stamp"
      , "of the event the guard is matched against. Elsewhere there is no such"
      , "event: at the top level, in a WHERE, in a HENCE or LEST, and in the body"
      , "of a function."
      , ""
      , "Write it in the PROVIDED of the action it is about. To use it in a"
      , "function or a rule defined elsewhere, pass it as an argument from there:"
      , "PROVIDED f THE TIME OF THE ACTION."
      ]
    JoinUnderLest ->
      [ "THE JOIN cannot be read under LEST."
      , ""
      , "LEST runs because the obligation was NOT completed — its join did not"
      , "fire — so there is no join to read. (Under a SHANT's LEST there is: the"
      , "act that broke the prohibition.) Under LEST, read THE DEADLINE (the"
      , "deadline that was missed) or THE ARMING instead."
      ]
    EnclosingHasNoDeadline ->
      [ "THE DEADLINE is the deadline of the obligation this expression sits in the"
      , "HENCE or LEST of, but that obligation has no closing edge — no WITHIN or"
      , "BEFORE on its act, and no WITHIN on its join line — so it has no deadline"
      , "to read."
      , ""
      , "Give the enclosing obligation a WITHIN or a BEFORE, or read THE JOIN"
      , "(under HENCE) or THE ARMING instead."
      ]
  where
    word = lifecyclePointWords p
    noun = case p of
      LifecycleJoin     -> "join"
      LifecycleDeadline -> "deadline"
      LifecycleArming   -> "arming"
      LifecycleInstant  -> "time of the action"
prettyCheckError (ArmingUnavailable _) =
  [ "THE ARMING cannot be read here: no obligation has been entered where this"
  , "is written."
  , ""
  , "THE ARMING is the instant an obligation was entered. It can be read in an"
  , "obligation's own lines (its party, its action and PROVIDED, its AFTER and"
  , "WITHIN, an EVERY's join line) and anywhere inside a HENCE or LEST. This is"
  , "outside all of them: at the top level, in a top-level rule's WHERE, in the"
  , "body of a function, or in an EVERY's IN, WHO or WHOSE, which are read"
  , "before any member's obligation is entered."
  , ""
  , "Write it in one of those places. To use it in a function or a rule defined"
  , "elsewhere, pass it as an argument from there: WITHIN 0 OF (f THE ARMING)."
  ]
prettyCheckError (AnchorNotAnInstant edge _ given) =
  [ "The anchor after OF in " <> article <> " " <> edgeWordText edge <> " is expected to be an instant — a NUMBER on"
  , "the trace's own clock, or a DATE — but is here of type"
  , ""
  , "  " <> prettyTypeForDisplay given
  ]
  where
    article = case edge of
      EdgeWithin -> "a"
      EdgeAfter  -> "an"
prettyCheckError (OpeningNotAnInstant _ given) =
  [ "AFTER opens the window: after a duration (a NUMBER, counted from the anchor"
  , "or from the obligation's own clock) or after an instant (a DATE). Its"
  , "argument is here of type"
  , ""
  , "  " <> prettyTypeForDisplay given
  ]
prettyCheckError (LastDayNotADay day given) =
  [ case day of
      OnDay {}       -> "EXPIRES ON takes a day: a DATE, or a NUMBER where the contract counts days."
      AfterLength {} -> "EXPIRES AFTER takes a length of time: a NUMBER of days, or a PERIOD."
  , "What is written here is of type"
  , ""
  , "  " <> prettyTypeForDisplay given
  ]
prettyCheckError (AbsoluteEdgeAnchored _) =
  [ "AFTER <date> names the instant the window opens, so it has nothing to"
  , "count from and cannot take OF <anchor>. Either drop the anchor (AFTER"
  , "<date>) or give AFTER a duration to count from it (AFTER d OF <anchor>)."
  ]
prettyCheckError (EmptyWindow _ d1 d2) =
  [ "This window closes before it opens: the WITHIN closes it " <> prettyRatio d2 <> " after its anchor,"
  , "and the AFTER opens it " <> prettyRatio d1 <> " after that same anchor, or later still — so"
  , "nothing can ever be performed in time."
  , ""
  , "The WITHIN names its anchor (WITHIN d2 OF …), and the AFTER counts from that"
  , "anchor or from an instant no earlier than it. To open at d1 and stay open"
  , "for d2 after that — the window [a+d1, a+d1+d2] — drop the anchor from the"
  , "WITHIN: bare AFTER d1 WITHIN d2 counts the WITHIN from the instant the"
  , "window opened. To keep both edges on one anchor, make d2 at least d1."
  ]
prettyCheckError (NegativeWindowOffset edge _ r) =
  [ edgeWordText edge <> " counts forward, so the count written after it cannot be negative: this one is " <> prettyRatio r <> "."
  , ""
  , "A window opens, and a deadline falls, a count after the day it is counted from."
  , "If the minus sign is a slip, write the count without it. If the sign comes"
  , "from the facts of a case, give the count as a name, and the rule that works"
  , "it out says what it is, and the window then opens, or the deadline falls,"
  , "before the day it is counted from."
  ]
prettyCheckError (NonWholePeriodCount _ word r) =
  [ "A period of " <> Text.dropWhileEnd (== 's') word <> "s counts whole " <> Text.dropWhileEnd (== 's') word <> "s: " <> prettyRatioExact r <> " is not a whole number."
  , ""
  , "A month or a year is not a fixed number of days, so a part of one has no agreed"
  , "last day, and a deadline that quietly counted only the whole ones would be a"
  , "different deadline from the one written. Write a whole count (2 months, or 18"
  , "months in place of 1.5 years), or count days (WITHIN 45 days), where a fraction"
  , "is allowed."
  ]
prettyCheckError (BeforeOnJoinLine _) =
  [ "BEFORE <date> is not accepted on a join line (ONCE … / UPON EACH …) —"
  , "only on the act. The join line's deadline is a WITHIN: write the absolute"
  , "date as WITHIN 0 OF <date>, which counts nothing from that instant."
  ]
prettyCheckError (RegulativeActorMismatch party performer actionName) =
  [ "An actor may only perform its own actions."
  , ""
  , "  " <> quotedName (getActual actionName)
      <> " is performed by " <> quotedName (getActual performer)
      <> ", not by " <> quotedName (getActual party) <> "."
  ]

-- | Where the manual explains what to write in place of @TYPICALLY@ and
-- @WITHAL@: the page, as a URL on a line of its own so that a terminal makes it
-- clickable.
--
-- This points at the file on @unstable@, not at legalese.com, which shows
-- @main@, where the page does not exist yet (the address would be a 404). When the
-- page is on @main@, @https://legalese.com/l4/reference/types/defaults-without-typically@
-- can replace it; every test and golden that shows the address moves with it.
defaultsWithoutTypicallyUrl :: Text
defaultsWithoutTypicallyUrl = "https://github.com/legalese/l4-ide/blob/unstable/doc/reference/types/defaults-without-typically.md"

prettyCheckWarning :: CheckWarning -> [Text]
prettyCheckWarning = \ case
  PatternMatchRedundant b ->
    [ "The following CONSIDER branch is redundant: "
    , ""
    ] <>
    map (("  " <>) . prettyBranchAsWritten) b
    <> [ ""
    ]
  PatternMatchesMissing b onlyFirst ->
    [ "The following branches still need to be considered:"
    , "" ]
    <>
    map (("  " <>) . prettyMissingBranchLhs) b
    <> [ "" ]
    <> concat
         [ [ "These are the first " <> Text.pack (show (length b)) <> " of the missing branches."
           , "Adding them may not be enough: the check can go silent while cases are still missing."
           , "" ]
         | onlyFirst ]
    <> waitUntilNote "branch" [ p | When _ p <- b ]
  PatternClausesMissing _ headName clauseCount rows ->
    [ (if clauseCount == 1 then "This clause does not cover all cases." else "This multi-clause definition does not cover all cases.")
        <> " The following clauses are still needed:"
    , "" ]
    <>
    map (("  " <>) . prettyMissingClauseLhs headName) rows
    <> [ "" ]
    <> waitUntilNote "clause" (concat rows)
  PatternClauseUnreachable _ headName (AfterClauseMatchingAnything 0) ->
    [ "This clause of " <> quotedName headName <> " is never used."
    , "The clause above it matches every input, so " <> quotedName headName <> " never gets this far."
    , "Move this clause above that one, or remove it."
    ]
  PatternClauseUnreachable _ headName (AfterClauseMatchingAnything k) ->
    [ "This clause of " <> quotedName headName <> " is never used, and neither "
        <> (if k == 1 then "is the clause" else "are the " <> Text.textShow k <> " clauses") <> " after it."
    , "The clause above it matches every input, so " <> quotedName headName <> " never gets this far."
    , "Move these clauses above that one, or remove them."
    ]
  PatternClauseUnreachable _ headName (AfterClauseBindingNewName names k) ->
    [ "This clause of " <> quotedName headName <> " is never used"
        <> (case k of
              0 -> ""
              1 -> ", and neither is the clause after it"
              _ -> ", and neither are the " <> Text.textShow k <> " clauses after it")
        <> ", because the clause above it with " <> newNames <> " matches every input."
    , listed <> (if single then " is not a value of its input's type, so it is a new name," else " are not values of their inputs' types, so they are new names,")
        <> " and a new name matches anything."
    , "If you meant a value, correct the spelling; if you meant to match anything, move that clause below the others."
    ]
    where
      single = length names == 1
      listed = Text.intercalate " and " (map quotedName names)
      newNames = (if single then "the new name " else "the new names ") <> listed
  PatternClauseUnreachable _ headName CoveredByClausesAbove ->
    [ "This clause of " <> quotedName headName <> " is never used."
    , "Every input it matches is already matched by a clause above it, and the first clause that matches is the one that applies."
    , "Remove it, or change its patterns."
    ]
  ClauseArityChanged _ headName patterns inputs ->
    [ "This definition of " <> quotedName headName <> " is not another clause of the clauses above it."
    , "Each of those has " <> Text.textShow patterns <> " pattern" <> (if patterns == 1 then "" else "s")
        <> ", and this one has " <> Text.textShow (length inputs) <> " input" <> (if length inputs == 1 then "" else "s")
        <> (if null inputs then "" else ", " <> Text.intercalate " and " (map quotedName inputs))
        <> ", so it is a separate rule, and what follows its name is the names it gives its inputs, not patterns."
    , "If it is meant as another clause, give it as many patterns as the others have; if it is a rule of its own, give it a GIVEN of its own."
    ]
  ClauseAnnotationUnused _ headName k annotation hasGiven ->
    [ "This " <> annotation <> " is above " <> whichClause <> " of " <> quotedName headName <> ", where it is not used."
    , "A rule written as clauses takes its " <> annotation <> " from " <> place <> " only."
    , "Move it there, or remove it."
    ]
    where
      place
        | annotation == "@nlg" = "the line above its first clause"
        | hasGiven = "above its GIVEN"
        | otherwise = "above its first clause"
      whichClause = case drop (k - 1) ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth"] of
        w : _ | k >= 1 -> "the " <> w <> " clause"
        _ -> "clause " <> Text.textShow k
  NlgOmitsNoInput name _ ->
    [ "This wording has `%_" <> name <> "%`, which leaves an input out, but the rule has no input `"
        <> name <> "`, so it prints as written."
    , "Write an input's own name after the underscore. For a percent sign meant literally, write `\\%`."
    ]
  NowInGuard word _ ->
    [ word <> " in a PROVIDED is the computer's own clock at the moment the program"
    , "runs, not the time of the action the condition is checked against."
    , ""
    , "So the same trace can give different answers on different days. To test"
    , "the time of the action, in the contract's own timeline, write"
    , "THE TIME OF THE ACTION."
    , "If the wall clock is what you mean, this warning can be ignored."
    ]
  LifecycleNounHidesName p _ defined imported ->
    [ lifecyclePointWords p <> " here is the lifecycle position, not "
        <> Text.intercalate ", " (map quotedName (defined <> imported)) <> "."
    , ""
    , "This program " <> whose <> " a value spelled " <> noun <> ", which " <> lifecyclePointWords p
    , "does not reach: after THE, " <> noun <> " always names the " <> Text.toLower noun <> " of the"
    , "obligation this is written under (or of the one it is handed to)."
    , ""
    , "To pass that value, write " <> noun <> " without THE."
    ]
    <> rename
    <> [ "jl4-service will not deploy a module while this warning stands." ]
    where
      noun = lifecyclePointNoun p
      whose = case (defined, imported) of
        (_ : _, _ : _) -> "defines and imports"
        ([], _)        -> "imports"
        (_, [])        -> "also defines"
      -- An imported value may be defined in a file this one does not own,
      -- so renaming it is offered only when this module defines them all.
      rename
        | null imported = [ "To keep " <> lifecyclePointWords p <> " and silence this warning, rename the value." ]
        | otherwise     = []
  FixityIgnoredNonBinary n _ ->
    [ "The fixity annotation on " <> quotedName (MkName emptyAnno n) <> " is ignored."
    , ""
    , "Fixity (@infixl, @infixr, @infix) can only be declared for a plain"
    , "binary infix operator, i.e. a definition of the shape"
    , ""
    , "  a OP b MEANS ..."
    , ""
    , "where a and b are the GIVEN inputs."
    ]
  DeprecatedExactly info -> case info.advice of
    DropTheKeyword line ->
      [ "EXACTLY is no longer needed here, and it is being retired."
      , "Nothing is broken: the file still checks, runs and exports as before."
      , ""
      , "A name written in an action already refers to the thing it names, and a"
      , "parenthesised expression is already read as an expression. Write"
      , ""
      , "  " <> line
      , ""
      , "in place of the EXACTLY and this rule means exactly what it means now."
      ]
    KeepItUnresolved ->
      [ "EXACTLY is being retired, but here it cannot simply be dropped."
      , ""
      , "What follows it does not name anything in scope. Written without the"
      , "keyword it would not be a reference at all: it would be a brand new"
      , "name, and a new name in an action matches anything. So removing the"
      , "keyword would change what this rule requires."
      , ""
      , "Say what the name should refer to, or -- if a placeholder really is"
      , "what you want -- give it a spelling that says so."
      ]
    KeepItShadowedByConstructor n ->
      [ "EXACTLY is being retired, but here it cannot simply be dropped."
      , ""
      , quotedName n <> " names two things here: a value, and a constructor."
      , "With the keyword this is the value. Without it, a name that is also a"
      , "constructor is read as the constructor -- so removing the keyword"
      , "would quietly change which events this rule accepts."
      , ""
      , "Rename one of the two, so the name means only one thing where you"
      , "write it, and then the keyword can go."
      ]
    KeepItBracketReadAsPattern n ->
      [ "EXACTLY is being retired, but here it cannot simply be dropped."
      , ""
      , "In what follows it, " <> quotedName n <> " is a constructor, or a name that is not"
      , "defined here. Without the keyword the brackets would be read as a"
      , "pattern for " <> quotedName n <> ", and the rule would be refused or mean something"
      , "else."
      , ""
      , "Keep the keyword, or give the whole expression a name in a WHERE and"
      , "write that name here. If " <> quotedName n <> " is meant to be defined, define it."
      ]
    KeepItField n ->
      [ "EXACTLY is being retired, but here it cannot simply be dropped."
      , ""
      , quotedName n <> " is a field. Written like this, it needs the keyword. Written"
      , "with 's it does not: in place of (" <> prettyLayout n <> " x), write (x's " <> prettyLayout n <> ")."
      , "Then the keyword can go."
      ]
    KeepItFollowedByInCall n ->
      [ "EXACTLY is being retired, but here it cannot simply be dropped."
      , ""
      , "What follows it is a call that starts with " <> quotedName n <> ", which refers"
      , "to something, and has an argument written with FOLLOWED BY. With the"
      , "keyword the whole is an expression. Without it, the same words in"
      , "brackets are usually read as a pattern, which does not read a call with"
      , "such an argument, so the rule would be refused."
      , ""
      , "Keep the keyword, or give the list a name in a WHERE and use the name in"
      , "the call."
      ]
  RenamedBuiltin _ old new ->
    [ "`" <> old <> "` has been renamed to " <> new <> "."
    , "Nothing is broken: the old spelling still means the same thing, so this"
    , "file checks and runs as before."
    , ""
    , "Write " <> new <> ", in one word and without backquotes, as every other"
    , "built-in is written. Some versions of L4 no longer accept the old spelling."
    ]
  RenamedLifecycleNoun _ old new ->
    [ old <> " has been renamed " <> new <> "."
    , "Nothing is broken: the old words still mean the same thing, so this file"
    , "checks and runs as before. A later release will stop reading " <> old <> ","
    , "so write " <> new <> "."
    ]
  DatedTimeOfTheAction _ op n always ->
    [ "THE TIME OF THE ACTION " <> op <> " " <> prettyRatio n <> (if always then " holds on every date." else " holds on no date.")
    , "A #TRACE in this file starts on a date, and on a dated trace the time of the"
    , "action is a day number: 739981 for 1 January 2026. A number below 365 comes"
    , "before 1 January 0001, so the comparison cannot tell one date from another."
    , ""
    , "Compare with a date instead, for example DATE_SERIAL (YMD 2026 1 10),"
    , "or with the difference from the start of the contract."
    ]
  CycleAlarm w -> cycleWarningText w
  LestWithoutDeadline info ->
    [ "This LEST can never be reached, because the rule has no deadline."
    , ""
    , meaning
    , "This rule has " <> missing <> afterNote <> ", so " <> never
    , ""
    , remedy <> " Otherwise, remove the LEST."
    ]
    where
      modalWord = case info.modal of
        DMust    -> "MUST"
        DDo      -> "DO"
        DMay     -> "MAY"
        DMustNot -> "MUST NOT"
      meaning = case info.modal of
        DMay -> "After MAY, the LEST is what follows when the permission goes unused until its deadline passes."
        _    -> "After " <> modalWord <> ", the LEST is what follows when the deadline passes without the action."
      missing
        | info.quantified = "no WITHIN or BEFORE on its action and no WITHIN on its ONCE or UPON EACH line"
        | otherwise       = "no WITHIN and no BEFORE"
      afterNote
        | info.opens = " (its AFTER says when the action may begin, not when it is due)"
        | otherwise  = ""
      never = case info.modal of
        DMay -> "the permission never runs out, and this LEST never follows."
        _    -> "it waits for its action however long it takes, and time alone never takes it to this LEST."
      addWhat
        | info.quantified = "a WITHIN (or a BEFORE) to the action, or a WITHIN to the ONCE or UPON EACH line"
        | otherwise       = "a WITHIN (or a BEFORE)"
      remedy = case info.modal of
        DMay -> "To say when the permission ends, add " <> addWhat <> "."
        _    -> "To say by when the action is due, add " <> addWhat <> "."
  SiblingLedgerRead w
    | Just rorSite <- w.unrunRor ->
    [ opening
    , ""
    , "  " <> side w.readerSide <> " reads " <> ledger <> " `" <> w.cell <> "`" <> at w.readVerb w.readSite <> ","
    , "  and " <> side w.writerSide <> " makes that record" <> at w.writeVerb w.writeSite
        <> " in a later alternative of the ROR" <> maybe "" (\ rng -> " on line " <> Text.pack (show rng.start.line)) rorSite <> "."
    , ""
    , "L4 runs no more of an ROR once an earlier alternative is fulfilled,"
    , "so a record a later alternative would have made can be missing, whichever side runs first."
    , "If a read could have seen such a record when the rule runs, evaluation stops with an error."
    , safe
    ]
    | otherwise ->
    [ opening
    , ""
    , "  " <> side w.readerSide <> " reads " <> ledger <> " `" <> w.cell <> "`" <> at w.readVerb w.readSite <> ","
    , "  and " <> side w.writerSide <> " makes that record" <> at w.writeVerb w.writeSite <> "."
    , ""
    , runs
    , "so such a read can see a record from its future, or miss one from its past."
    , "If that happens when the rule runs, evaluation stops with an error."
    , safe
    ]
    where
      isEvery = w.op == "EVERY"
      opening
        | isEvery   = "The members of this EVERY may read each other's records:"
        | otherwise = "The two sides of this " <> w.op <> " may read each other's records:"
      runs
        | isEvery   = "L4 runs the members of an EVERY one after another, each over the whole trace,"
        | w.op == "ROR" = "A side of this ROR can refuse or uses an assumed name: the side that refuses makes no more records, and the one that uses an assumed name is run over the whole trace before the other starts,"
        | otherwise = "L4 runs one side of " <> article <> " " <> w.op <> " over the whole trace before it starts the other,"
      article = if w.op == "ROR" then "an" else "a"
      safe
        | isEvery   = "A record made before the EVERY starts, or kept in each member's own ledger, is safe."
        | otherwise = "A record made before the " <> w.op <> " starts, or read only on the side that makes it, is safe."
      ledger = if w.official then "OFFICIAL's" else "a party's own"
      side o
        | isEvery = "each member"
        | otherwise = case (o.rule, o.range) of
            (Just r, _)    -> let t = prettyLayout r in if "`" `Text.isPrefixOf` t then t else "`" <> t <> "`"
            (_, Just rng)  -> "the side on line " <> Text.pack (show rng.start.line)
            _              -> "one side"
      at verb = \ case
        Just rng -> " (" <> verb <> ", line " <> Text.pack (show rng.start.line) <> ")"
        Nothing  -> " (" <> verb <> ")"
  EndingRemark n -> case n of
    PerformanceUnpaid {} ->
      [ "If this contract is ended after " <> n.after <> " and before this is done, it is dropped:"
      , ""
      , "  " <> n.duty
      , ""
      , "What follows from a failure is kept, and what follows from a performance is not" <> upTo n.endedAt <> "."
      , "To keep it, take it out of the part that ends, and write beside that part, joined with RAND:"
      , ""
      , "  " <> n.beside
      , ""
      , "The clause is a MAY, and not the MUST of the duty it waits for: the duty itself stays in the part, and a MUST beside the part would still be owed when the part has ended, and be breached when its time is over."
      ] <> (if n.ofAnOr
              then [ "The duty it waits for is a side of an ROR, and the clause is not a side of it:"
                   , "when the other side of the ROR is done as well, the ROR is fulfilled and the duty shown above goes with it, but beside the part it is owed after the performance, whatever the other side does." ]
              else [])
        <> minding n.mind
    InstalmentDropped {} ->
      [ "This is part of what follows from a failure. If the contract is ended" <> upTo n.endedAt <> " and this is not done, it is dropped:"
      , ""
      , "  " <> n.duty
      , ""
      , "What follows from a failure is kept until the party who failed does what is asked, and this comes after " <> n.after <> "."
      , "To keep both, write them side by side after the LEST:"
      , ""
      , "  " <> n.beside
      , ""
      , "Both times then count from the failure, so give the second one the time of both."
      ]
    FollowsDropped {} ->
      [ "This follows an ending that is itself in a part that can be ended" <> upTo n.endedAt <> "."
      , "If that comes first, or before this is done, this is dropped:"
      , ""
      , "  " <> n.follows
      , ""
      ] <> case n.again of
        Just clause ->
          [ "To keep it, take it out, and write beside the outer part, joined with RAND, a clause of its own:", "" ]
            <> map ("  " <>) (Text.lines clause) <> minding n.mind
        Nothing -> [ "To keep it, take it out, and write beside the outer part, joined with RAND, a clause of its own that waits for the same ending and leads to this." ]
    RoundKeptByLest {} ->
      [ "If this contract is ended" <> upTo n.endedAt <> ", the round that this LEST leads back to can still be owed after the end, as if for the failure."
      , "What follows from a failure is kept."
      , ""
      , "Start the next round in the HENCE of the late performance, and not from the LEST."
      , ""
      , "This LEST is in the rule " <> quotedText n.rule <> maybe "" (\ r -> ", on line " <> Text.pack (show r.start.line)) n.site <> ", and leads back to it."
      ]
    DutyAfterLastDay {} ->
      [ (if n.ofAnOr then "This side of an ROR is due after the last day of the term: " else "This duty is due after the last day of the term: ")
          <> n.due <> ", against " <> n.lastDay <> upToLine n.endedAt <> ":"
      , ""
      , "  " <> n.duty
      , ""
      , "When the last day is over the term ends, and a duty that is still pending is dropped; the run says so in a note."
      , "If the duty is meant to be done inside the term, give it a time inside the term."
      , "If it is meant to survive the term, take it out, and write it after the term, in its HENCE, or beside the term, joined with RAND."
      , "If it is meant to go with the term, nothing needs to be done."
      ]
    BanEndsWithTerm {} ->
      let what = if n.term then "term" else "part" in
      [ "This ban ends when the " <> what <> " it is in ends" <> upTo n.endedAt <> ":"
      , ""
      , "  " <> n.ban
      , ""
      , "A ban on subletting should end with the lease, and a duty of secrecy should not; L4 cannot tell which this is."
      , "If the ban is meant to outlive the " <> what <> ", write it again after the " <> what <> ", in its HENCE, or beside the " <> what <> ", joined with RAND."
      , "If it is meant to end with the " <> what <> ", nothing needs to be done."
      ]
    WindowOnPower {} ->
      [ n.window <> " here says " <> (if n.opens then "from" else "until") <> " when this act can end the part. "
          <> (if n.opens then "The part does not end by itself then." else "The part does not end when that time is over.")
      , "To end it on a day, use EXPIRES ON or EXPIRES AFTER."
      ]
    BanForbidsEnding {} ->
      [ "The act that ends this part" <> upTo n.endedAt <> " is one that this ban in it forbids:"
      , ""
      , "  " <> n.ban
      , ""
      , "The act that ends a promise is not judged by it, so doing it is no breach."
      , "To make it one, write the ban beside the part, with an ending of its own that this act does not match."
      ]
    EndsAtAnything {} ->
      [ quotedText n.newName <> " is not the name of an act, so it is a new name, and any act by " <> n.doer <> " "
          <> (case n.role of { EndsThePart -> "ends the part."; SetsTheLastDay -> "sets the last day."; TakesItBack -> "takes the notice back." })
      , "If you meant one act, check its spelling. If you meant any act, say so with PROVIDED TRUE."
      ]
    ExitByRor {leadsOn = Just more} ->
      [ "This permission is one side of an ROR. If nobody does anything, and nothing ends this part of the contract first, "
          <> (if n.dated
                then "the ROR is fulfilled by the end of the permission's time, and the duty on the other side" <> upToLine more.dutyAt <> " falls away, even if it was missed by then:"
                else "the ROR is never broken, even when the duty on the other side" <> upToLine more.dutyAt <> " is missed, because the permission has no last day:")
      , ""
      , "  " <> n.exit
      , ""
      , meant
      , if more.several
          then "If it is not, write it so that this permission takes nothing away until it is used:"
          else "If it is not, write it so that the duty stays until the permission is used:"
      , ""
      , "  " <> fromMaybe "UNTIL ... (the permission, with DOES in place of MAY)" n.heading
      , "    HENCE " <> fromMaybe "... (what follows the permission now)" more.following
      , "    " <> fromMaybe (if more.several then "... (all the other sides, with ROR between them)" else "... (the other side" <> upToLine more.dutyAt <> ")") more.owed
      ] <> [ "", "The manual has a recipe for each kind of clause, under \"When the Text Says Or\"." ]
    ExitByRor {} | n.dated ->
      let ways = case n.lestAdvice of { LestPrinted _ -> True; LestInWords -> True; _ -> False }
      in
      [ "This permission is one side of an ROR, and it has a time. If nobody uses it by then, and nothing ends this part of the contract first, it lapses, and a permission that lapses is fulfilled, so the whole ROR is fulfilled, and the duty on the other side goes with it, even one that falls due first:"
      , ""
      , "  " <> n.exit
      , ""
      , "Using it in time also counts as performing the contract, and a breach before it is forgotten, unless the same act also ends this part of the contract."
      , "A permission with a time and no LEST of its own that is another side of this ROR has this effect too, so write each of them " <> (if ways then "in one of the ways below." else "this way.")
      , ""
      , meant
      , ""
      ] <> (case n.lestAdvice of
              LestPrinted ls ->
                [ "If the duty is to begin only when the permission has lapsed, write the duty as its LEST, with its time counted from the start:", "" ]
                  <> map ("  " <>) ls <> [ "" ]
              LestInWords ->
                [ "If the duty is to begin only when the permission has lapsed, write the duty as the LEST of the permission, with its time counted from the start by OF THE ARMING; the permission has to lapse before the duty's last day.", "" ]
              LestTooLate ->
                [ "The duty is not offered as the LEST of the permission: the permission lasts as long as the duty, or longer, so the duty would begin after its own last day.", "" ]
              NoLest -> [])
        <> (case n.heading of
              Just h ->
                [ "If the duty is to run from the start, and using the permission is to end it, so that doing the duty early counts, write this over the other side, as a heading, with the other side indented under it:"
                , ""
                , "  " <> h
                ]
              Nothing ->
                [ "If the duty is to run from the start, and using the permission is to end it, so that doing the duty early counts, write the permission as a heading over the other side, with the same time, and the other side indented under it." ])
        <> [ ""
           , "The time there is the time to do the act in: an act after it ends nothing."
           , "L4 notes that a time on an ending line does not end the part by itself, and that is meant here."
           ]
    ExitByRor {} ->
      [ "This permission is one side of an ROR, so using it counts as performing the contract, and a breach before it is forgotten, unless the same act also ends this part of the contract:"
      , ""
      , "  " <> n.exit
      , ""
      ] <> (case n.heading of
              Just h ->
                [ "If it is meant to end the contract, write this over the other side, as a heading, with the other side indented under it:"
                , ""
                , "  " <> h
                ]
              Nothing ->
                [ "If it is meant to end the contract, write the permission as a heading over the other side, and indent the other side under it." ])
    where
      meant = "If that is what you mean, because doing nothing is meant to be enough, leave it as it is."
      -- what the clause does not do by itself
      minding = \ case
        []    -> []
        minds -> "" : map mindText minds
      mindText = \ case
        InputsOutside names -> Text.intercalate ", " names <> (if length names == 1 then " has" else " have") <> " no meaning there: make the clause a rule of its own, and give it what it needs as an input, or write the value."
        OnlyOnce -> "It is for one performance. If the act can be done again, give the clause a name, and start it again after its HENCE: HENCE (… RAND that name)."
        NoTimeLimit -> "It has no time limit, so it still waits when the part has ended, and an act then has the same consequence. A WITHIN on it stops that."
      upTo = maybe "" (\ r -> " (the ending on line " <> Text.pack (show r.start.line) <> ")")
      upToLine = maybe "" (\ r -> " (line " <> Text.pack (show r.start.line) <> ")")
      quotedText t = "`" <> Text.dropAround (== '`') t <> "`"
  SameRuleOnBothSides c ->
    [ "This " <> c.op <> " has the same rule " <> times <> ", " <> quoted <> ":"
    , ""
    , "  " <> quoted <> at c.firstAt <> " and " <> quoted <> at c.secondAt <> ","
    , ""
    , "and it makes a record of " <> ledger <> " `" <> c.cell <> "`" <> atWrite <> "."
    , "Each copy takes every event the RAND takes, so each makes its own record, and the ledger holds at least one for each copy."
    , "A RECALL ALL over records made on the sides of a RAND lists every record, and a count over that list counts each; a plain RECALL gives the last, one value."
    , "If that is meant, nothing is wrong."
    , "If the copies are one duty, write it once; to keep copies apart, give each its own input (a charge number in the act), so that each takes only its own."
    ]
    where
      times = if c.copies == 2 then "on both sides" else "on " <> Text.pack (show c.copies) <> " sides"
      -- a rule's name prints in backticks already; anything else is quoted
      quoted = let t = Text.unwords (Text.words c.copy) in if "`" `Text.isPrefixOf` t then t else "`" <> t <> "`"
      ledger = if c.official then "OFFICIAL's" else "a party's own"
      at = \ case
        Just rng -> " (line " <> Text.pack (show rng.start.line) <> ")"
        Nothing  -> ""
      atWrite = case c.writeSite of
        Just rng -> " (" <> c.writeVerb <> ", line " <> Text.pack (show rng.start.line) <> ")"
        Nothing  -> " (" <> c.writeVerb <> ")"
  ListHoldsOnlyBullets _ items ->
    [ "LIST is followed here by bullets, and bullets are a list already, so this is a list that holds one list: the list of the bullets."
    , "A rule that counts the members of it, or asks something of each of them, sees one member."
    , ""
    , "If the list of the bullets is what you meant, write ( in place of LIST, and ) after the last bullet"
        <> (if null items then "." else ":")
    ]
      <> (if null items then [] else "" : "  (" : map ("    • " <>) (init items) <> ["    • " <> last items <> ")"])
      <>
    [ ""
    , "Where the bullets are the whole of a definition, they need no brackets: take out the word LIST."
    , ""
    , "If you do mean a list that holds one list, write the inner list on one line, in brackets, with its own LIST: LIST (LIST 1, 2)."
    ]
  PercentReachChanged c ->
    [ "A % divides only what is written just before it, so this % divides the last input of the call, not what the call gives."
    , "Value may change, unless what the call gives is a fixed multiple of that input."
    , "This now reads as"
    , ""
    , "  " <> c.nowReads
    , ""
    , "Until this release, a % after the last input of a call divided what the call gives, and this read as"
    , ""
    , "  " <> c.usedToRead
    , ""
    , "If that was the meaning, write those brackets in. If the new reading is the meaning, put brackets around the input and its %, as above, and this warning goes."
    , "This warning is a one-release transition aid."
    ]
  OpenedFieldShadowsDefinition s ->
    [ "This name is read as a field of " <> prettyLayout s.binder.binderName
        <> ", not as the " <> what <> " of the same name:"
    , ""
    , "  " <> quotedName s.fieldRead
    , ""
    , "A field of a record input outranks a " <> what <> " it shares a name"
    , "with, so the input decides what the body says. Write"
    , ""
    , "  " <> openedProjection s.fieldRead s.binder
    , ""
    , "if that is what you meant, and rename one of the two if it is not."
    ]
    where
      what = case s.shadowed of
        ShadowedConstructor -> "constructor"
        ShadowedDefinition  -> "definition"
  DeprecatedAssume info ->
    [ "ASSUME is an older way of introducing a name, and it is being retired."
    , reassurance
    ] <> body
    where
      -- An @export that reads a top-level ASSUME with no type is refused
      -- (smucclaw/l4-ide#1155), so for that one "exports as before" is not so.
      reassurance = case (info.role, info.place) of
        (AssumeUntypedRole, AtTopLevel) ->
          "Retiring it breaks nothing, but an @export cannot read this one while it has no type."
        _ | info.hasTypically -> "The TYPICALLY written on it is reported as an error of its own, and that stops the file."
          | otherwise -> "Nothing is broken: the file still checks, runs and exports as before."
      n = info.name
      shown = "  " <> quotedName n
      line = fromMaybe ("GIVEN " <> prettyLayout n <> " IS A <type>") info.replacement
      -- Where the value goes, by where the ASSUME sits. Each alternative
      -- completes the sentence its role started ("Say that", "Say what kind
      -- of thing it is").
      givenAdvice = case info.place of
        AtTopLevel ->
          [ "with a GIVEN indented under the heading of the section whose rules"
          , "read it (add a § heading if the file has none):"
          , ""
          , "  § <heading>"
          , "      " <> line
          ]
        InWhere ->
          [ "as an input of the rule, on its own GIVEN, since this ASSUME sits"
          , "inside a WHERE and a section GIVEN cannot reach it:"
          , ""
          , "  " <> line
          ]
      annotationsNote
        | info.annotated =
            [ ""
            , "Keep any @desc or @ref written above it: they go above the GIVEN line"
            , "the same way."
            ]
        | otherwise = []
      aliasNote = case info.aliases of
        [] -> []
        as ->
          [ ""
          , "The ASSUME also names it " <> Text.intercalate ", " (map quotedName as) <> "."
          , "A GIVEN cannot carry an AKA, so write " <> quotedName n <> " wherever the other"
          , "name was used."
          ]
      refuseAside =
        [ ""
        , "(If this ASSUME instead marked a case the rules cannot answer, that is"
        , "REFUSE \"<the reason>\" -- see doc/reference/control-flow/REFUSE.md.)"
        ]
      manual page = ["", "The manual explains the move: " <> page]
      body = case info.role of
        AssumeTermRole ->
          [ "This one leaves", "", shown, ""
          , "open for somebody outside the file to supply. Say that"
          ] <> givenAdvice <> annotationsNote <> aliasNote <> refuseAside
            <> manual "doc/reference/types/ASSUME.md."
        AssumeUntypedRole ->
          [ "This one leaves", "", shown, ""
          , "with no type written. Say what kind of thing it is,"
          ] <> givenAdvice <> annotationsNote <> aliasNote <> refuseAside
            <> manual "doc/reference/types/ASSUME.md."
        AssumeTypeRole ->
          [ "This one names a kind of thing", "", shown, ""
          , "without saying what it is made of. Write that as a DECLARE with no"
          ] <> (case info.place of
                  AtTopLevel -> [ "parts listed:" ]
                  InWhere    -> [ "parts listed, at the top of the file, since a WHERE cannot hold one:" ])
            <> [ "", "  " <> fromMaybe ("DECLARE " <> prettyLayout n) info.replacement ]
            <> manual "doc/reference/types/DECLARE.md,"
            <> [ "under Opaque Types (a type that is named but not described)." ]
        AssumeAnyTypeRole ->
          [ "This one gives", "", shown, ""
          , "a type that could be anything, so no value can ever be supplied for it."
          , "If it marks a case the rules cannot answer, write in its place"
          , ""
          , "  REFUSE \"<the reason>\""
          ] <> manual "doc/reference/control-flow/REFUSE.md."

-- | Why a branch or a clause is still needed after one for every party, or for
-- every action, where one of these patterns stands for a WAITUNTIL
-- ('missingWaitUntils', 'warnWaitUntilPart').
waitUntilNote :: Text -> [Pattern Resolved] -> [Text]
waitUntilNote kind ps
  | part : _ <- mapMaybe waitUntilPartNamed ps =
      [ "The event may be a WAITUNTIL, which nobody acted in: its " <> part <> " is none that a " <> kind <> " can name." ]
  | any holdsWaitUntil ps =
      [ "A WAITUNTIL is an event too. Nobody acted in it, so a " <> kind <> " that names a party or an action does not match it." ]
  | otherwise = []
  where
    holdsWaitUntil = any (`sameResolved` waitUntilRef) . toList

-- | The word for a WAITUNTIL's party or action, if this pattern stands for one
-- ('warnWaitUntilPart').
waitUntilPartNamed :: Pattern Resolved -> Maybe Text
waitUntilPartNamed = \ case
  PatApp _ r []
    | r `sameResolved` neverMatchesPartyRef -> Just "party"
    | r `sameResolved` neverMatchesActRef   -> Just "action"
  _ -> Nothing

-- | A branch the drafter wrote, for a warning about it: the pattern through
-- 'prettyMissingPattern', so that a number prints as the branch spells it,
-- and the body through the generic printer. The generic printer would write
-- the redundant @WHEN 1.0 THEN …@ after @WHEN 1 THEN …@ as @WHEN 1 THEN …@,
-- naming the other branch.
prettyBranchAsWritten :: Branch Resolved -> Text
prettyBranchAsWritten (MkBranch _ lhs body) = prettyMissingBranchLhs lhs <> " " <> prettyLayout body

-- | Render a synthesized missing branch as valid, pasteable L4 (the
-- pattern rendering itself is 'prettyMissingPattern').
prettyMissingBranchLhs :: BranchLhs Resolved -> Text
prettyMissingBranchLhs = \ case
  When _ p | Just _ <- waitUntilPartNamed p -> prettyMissingPattern False p
  When _ p    -> "WHEN " <> prettyMissingPattern False p <> " THEN"
  o@Otherwise {} -> prettyLayout o

-- | Render a synthesized missing CLAUSE of a multi-clause pattern-matching
-- group as valid, pasteable L4: a new DECIDE clause line ending at IS with
-- no body — the clause-level analogue of 'prettyMissingBranchLhs''s
-- @WHEN … THEN@. The DECIDE form is always valid to paste because a group
-- accepts DECIDE-form and MEANS-form clauses interchangeably
-- ('L4.Parser.pmClause'). Clause argument positions parse as
-- 'L4.Parser.atomicPattern', so applied constructors must be parenthesised:
-- every column is rendered with @nested=True@.
prettyMissingClauseLhs :: Name -> [Pattern Resolved] -> Text
prettyMissingClauseLhs headName row =
  "DECIDE " <> quotedName headName
    <> Text.concat (map ((" " <>) . prettyMissingPattern True) row)
    <> " IS"

-- | Render a synthesized pattern as valid, pasteable L4. The generic
-- layout printer is not suitable here: it does not parenthesize nested
-- non-nullary constructor patterns (@wa JUST `_`@ instead of
-- @wa (JUST `_`)@), and it prints cons patterns by the internal constructor
-- name instead of the FOLLOWED BY surface syntax. A WAITUNTIL of
-- 'missingWaitUntils' is written as the pattern that matches it, an EVENT with
-- its party and action open.
prettyMissingPattern :: Bool -> Pattern Resolved -> Text
prettyMissingPattern nested0 = go nested0 . writable
  where
    writable = \ case
      PatApp a c [at] | c `sameResolved` waitUntilRef -> PatApp a eventCRef [wildcard, wildcard, at]
      -- a list, which the analysis lists by its constructor's internal name
      PatApp a c [p, ps] | getUnique c == consUnique -> PatCons a (writable p) (writable ps)
      PatApp a c ps  -> PatApp a c (map writable ps)
      PatCons a p ps -> PatCons a (writable p) (writable ps)
      p              -> p
    wildcard = PatVar emptyAnno underscoreRef

    go :: Bool -> Pattern Resolved -> Text
    go _ p | Just _ <- waitUntilPartNamed p = "OTHERWISE"
    go _ p@PatVar {} = prettyLayout p
    go _ p@(PatApp _ _ []) = prettyLayout p
    go nested (PatApp a c ps) =
      parensIf nested (prettyLayout (PatApp a c []) <> " " <> Text.unwords (map (go True) ps))
    go nested (PatCons _ ph pt) =
      parensIf nested (go True ph <> " FOLLOWED BY " <> go True pt)
    go _ (PatLit _ lit) = literalAsWritten lit
    go nested p@PatExpr {} = parensIf nested (prettyLayout p)

    parensIf b txt = if b then "(" <> txt <> ")" else txt

-- | A number as its clause spelled it: @1.0@, @0.10@, @100_000@, @-1@. The
-- token is read off the literal's own annotation, which is the first
-- spelling the clauses give the number ('checkClauseMatrix'), so a number
-- with more digits than a double holds prints with every digit; a number
-- without a token prints through the generic printer, exactly
-- ('litKeyToLit').
--
-- A piece of text prints as L4 writes it: every printable character as it
-- is, @"@ and @\\@ escaped ('L4.Print.escapeStringLiteral'). It is not read
-- off the token: the token's text is the source slice, quotes and escapes
-- as written, which for a text spelled across lines, or with a tab or a
-- zero-width space typed in, holds that character raw and would break the
-- suggested clause over two lines or hide the character. (Before the
-- token kept the slice its display was 'L4.Lexer.showStringLit' of the
-- decoded text, which would write @"São Paulo"@ as @"S\227o Paulo"@.) A text
-- with a character that does not print is written with Haskell-style
-- escapes instead ('L4.Lexer.showStringLit'), which L4 reads back.
literalAsWritten :: Lit -> Text
literalAsWritten lit = case lit of
  StringLit _ t
    | Text.all isPrint t -> prettyLayout lit
    | otherwise -> Lexer.showStringLit t
  NumericLit {} -> case runExcept (ExactPrint.concreteNodesToTokens lit) of
    Right toks
      | (tok : _) <- [ t | t@(Lexer.MkPosToken _ (Lexer.TLiterals _)) <- toks ]
      -> Lexer.displayPosToken tok
    _ -> prettyLayout lit


-- | Render a fixity declaration the way the user writes it, e.g. "@infixl 6".
prettyFixityDecl :: (Int, FixityDirection) -> Text
prettyFixityDecl (prio, dir) = fixityHerald dir <> " " <> Text.pack (show prio)

-- | Forms a plural when needed.
prettyCount :: Int -> Text -> Text
prettyCount i txt = Text.pack (show i) <> " " <> txt <> (if i == 1 then "" else "s")

-- Note [Vocabulary of the NonDistinct messages]
-- ~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
-- Four of these five now use words a reader of @doc/@ already has:
-- @constructors@, @fields@, @inputs@. 'NonDistinctQuantifiers' deliberately
-- does NOT, and a sweep that "finishes the job" here would make it wrong.
--
-- Its subject is the type variables of a polymorphic signature, not a rule's
-- inputs, so "input" would be false; and "quantified" and "polymorphic" each
-- carry meaning no plainer word carries. Left as it stands, on purpose, until
-- someone has a better sentence rather than merely a shorter one.
-- See CLAUDE.md section 7.
prettyNonDistinctContext :: NonDistinctContext -> [Text]
prettyNonDistinctContext NonDistinctConstructors =
  [ "All constructors of an enumeration type must have distinct names." ]
prettyNonDistinctContext NonDistinctSelectors =
  [ "All fields of a record type must have distinct names." ]
prettyNonDistinctContext NonDistinctQuantifiers =
  [ "All quantified variables in a polymorphic type must have distinct names." ]
prettyNonDistinctContext NonDistinctTypeAppForm =
  [ "In a type declaration, the type and all its inputs must have distinct names." ]
prettyNonDistinctContext NonDistinctTermAppForm =
  [ "In a definition, the defined term and all its inputs must have distinct names." ]

prettyTypeMismatch :: ExpectationContext -> Type' Resolved -> Type' Resolved -> [Text]
prettyTypeMismatch ExpectIfConditionContext expected given =
  standardTypeMismatch [ "The condition in IF-THEN-ELSE and BRANCH-IF-THEN-OTHERWISE constructs is expected to be of type" ] expected given
prettyTypeMismatch (ExpectOperatorArgContext op i) expected given =
  standardTypeMismatch
    [ maybe "The input" (\ n -> "The " <> prettyOrdinal n <> " input") i
        <> " of " <> operator <> " is expected to be of type"
    ] expected given
  where
    -- A keyword as it is, a symbol quoted, as in "The input of '%'".
    operator
      | Text.any isAlpha op = op
      | otherwise           = "'" <> op <> "'"
prettyTypeMismatch ExpectPercentArgumentContext expected given =
  standardTypeMismatch [ "The input to '%' is expected to be of type" ] expected given
prettyTypeMismatch ExpectPostUrlContext expected given =
  standardTypeMismatch [ "The URL given to POST is expected to be of type" ] expected given
prettyTypeMismatch ExpectPostHeadersContext expected given =
  standardTypeMismatch [ "The headers given to POST are expected to be of type" ] expected given
prettyTypeMismatch ExpectPostBodyContext expected given =
  standardTypeMismatch [ "The body given to POST is expected to be of type" ] expected given
prettyTypeMismatch ExpectConcatArgumentContext expected given =
  standardTypeMismatch [ "The input to CONCAT is expected to be of type" ] expected given
prettyTypeMismatch ExpectAsStringArgumentContext _expected given =
  [ "The input to AS STRING is expected to be NUMBER, BOOLEAN, DATE, or STRING."
  , "I inferred this input to have type " <> prettyLayout given
  ]
prettyTypeMismatch ExpectConsArgument2Context expected given =
  standardTypeMismatch [ "The second input to FOLLOWED BY is expected to be of type" ] expected given
prettyTypeMismatch (ExpectClauseInputContext h i declared) expected given =
  let (e, g) = prettyMismatchedTypes expected given in
  [ if declared
      then "The " <> prettyOrdinal i <> " input of " <> quotedName (MkName emptyAnno h) <> " is declared to be of type"
      else "From looking at the context, I have inferred that the " <> prettyOrdinal i <> " input of " <> quotedName (MkName emptyAnno h) <> " is of type"
  , ""
  , "  " <> e
  , ""
  , "but the pattern written for it here is of type"
  , ""
  , "  " <> g
  ]
prettyTypeMismatch (ExpectPatternScrutineeContext scrutinee) expected given =
  let (e, g) = prettyMismatchedTypes expected given in
  [ "A pattern in a WHEN-clause of a CONSIDER construct is expected to have the type of the expression being matched."
  , "The expression being matched here is"
  , ""
  , "  " <> prettyLayout scrutinee <> " (at " <> prettySrcRangeM (rangeOf scrutinee) <> ")"
  , ""
  , "of type"
  , ""
  , "  " <> e
  , ""
  , "but the type of this pattern is"
  , ""
  , "  " <> g
  ]
prettyTypeMismatch ExpectIfBranchesContext expected given =
  let (e, g) = prettyMismatchedTypes expected given in
  [ "All branches of an IF-THEN-ELSE or a BRANCH must have the same type."
  , "From looking at the context, I have inferred that this type must be"
  , ""
  , "  " <> e
  , ""
  , "but this branch is of type"
  , ""
  , "  " <> g
  ]
prettyTypeMismatch ExpectConsiderBranchesContext expected given =
  let (e, g) = prettyMismatchedTypes expected given in
  [ "All branches in a CONSIDER construct must have the same type."
  , "From looking at the context, I have inferred that this type must be"
  , ""
  , "  " <> e
  , ""
  , "but this branch is of type"
  , ""
  , "  " <> g
  ]
prettyTypeMismatch ExpectHomogeneousListContext expected given =
  let (e, g) = prettyMismatchedTypes expected given in
  [ "All elements in a LIST literal must have the same type."
  , "From looking at the context, I have inferred that this type must be"
  , ""
  , "  " <> e
  , ""
  , "but this element is of type"
  , ""
  , "  " <> g
  ]
prettyTypeMismatch (ExpectDecideSignatureContext Nothing) expected given =
  standardTypeMismatch [ "From looking at the context, I have inferred that the type of this definition must be" ] expected given
prettyTypeMismatch (ExpectDecideSignatureContext (Just range)) expected given =
  standardTypeMismatch [ "The type of this definition must match its type signature at " <> prettySrcRange range <> ", namely" ] expected given
prettyTypeMismatch (ExpectAssumeSignatureContext Nothing) expected given =
  standardTypeMismatch [ "From looking at the context, I have inferred that the type of this assumption must be" ] expected given
prettyTypeMismatch (ExpectAssumeSignatureContext (Just range)) expected given =
  standardTypeMismatch [ "The type of this assumption must match its type signature at " <> prettySrcRange range <> ", namely" ] expected given
prettyTypeMismatch (ExpectTypicallyValueContext n) expected given =
  standardTypeMismatch [ "The TYPICALLY value for " <> quotedName n <> " is expected to be of type" ] expected given
prettyTypeMismatch (ExpectAppArgContext True r _i) expected given =
  standardTypeMismatch
    [ "The value that the field"
    , ""
    , "  " <> prettyResolvedWithRange r
    , ""
    , "is read from is expected to be of type"
    ] expected given
prettyTypeMismatch (ExpectAppArgContext False r i) expected given =
  standardTypeMismatch
    [ "The " <> prettyOrdinal i <> " input of function "
    , ""
    , "  " <> prettyResolvedWithRange r
    , ""
    , "is expected to be of type"
    ] expected given
prettyTypeMismatch (ExpectNamedArgContext r nr) expected given =
  standardTypeMismatch
    [ "The input"
    , ""
    , "  " <> prettyResolvedWithRange nr
    , ""
    , "of function"
    , ""
    , "  " <> prettyResolvedWithRange r
    , ""
    , "is expected to be of type"
    ] expected given
prettyTypeMismatch (ExpectBinOpArgContext txt i) expected given =
  standardTypeMismatch
    [ "The " <> prettyOrdinal i <> " input of " <> txt <> " is expected to be of type" ]
    expected given
prettyTypeMismatch ExpectRegulativePartyContext expected given =
  standardTypeMismatch [ "The PARTY clause of a regulative rule is expected to be of type" ] expected given
prettyTypeMismatch ExpectRegulativeActionContext expected given =
  standardTypeMismatch [ "The DO clause of a regulative rule is expected to be of type" ] expected given
prettyTypeMismatch (ExpectActionPatternReferenceContext n) expected given =
  standardTypeMismatch
    [ "In this action, " <> quotedName n <> " names something already in scope, so it"
    , "refers to that thing rather than introducing a new name. Read that way it"
    , "does not fit the slot it is in, which is expected to be of type"
    ]
    expected given
    <> [ ""
       , "There are two ways to fix this, and which one is right depends on what"
       , "you meant. If you meant the thing " <> quotedName n <> " names, then this action's"
       , "type is wrong here. If you meant a name that stands for anything, give"
       , "it a spelling nothing else is using."
       ]
prettyTypeMismatch ExpectRegulativeDeadlineContext expected given =
  standardTypeMismatch [ "The WITHIN clause of a regulative rule is expected to be of type" ] expected given
  <> withinGotDate given
prettyTypeMismatch ExpectRegulativeFollowupContext expected given =
  standardTypeMismatch [ "The HENCE clause of a regulative rule is expected to be of type" ] expected given
prettyTypeMismatch ExpectEndedPartContext expected given =
  standardTypeMismatch [ "What UNTIL or EXPIRES ends is a contract or a part of one, and is expected to be of type" ] expected given
prettyTypeMismatch ExpectRegulativeContractContext expected given =
  standardTypeMismatch [ "The contract passed to a TRACE directive is expected to be of type" ] expected given
prettyTypeMismatch ExpectRegulativeTimestampContext expected given =
  standardTypeMismatch [ "The timestamp passed to an event in a TRACE directive is expected to be of type" ] expected given
prettyTypeMismatch ExpectDatedTraceStampContext expected given =
  standardTypeMismatch
    [ "This #TRACE starts at a DATE, so each time written in its events, and each WAITUNTIL, is a DATE too."
    , "The time here is expected to be of type" ] expected given
prettyTypeMismatch ExpectRegulativeEventContext expected given =
  standardTypeMismatch [ "The event expr passed to a TRACE directive is expected to be of type" ] expected given
prettyTypeMismatch ExpectRegulativeProvidedContext expected given =
  standardTypeMismatch [ "The PROVIDED clause for filtering the ACTION is expected to be of type" ] expected given
prettyTypeMismatch ExpectPartyActionAgreementContext expected given =
  standardTypeMismatch
    [ "An actor may only be obligated to perform its own actions."
    , "This action's actor is expected to match the party, of type"
    ] expected given
prettyTypeMismatch ExpectAssertContext expected given =
  standardTypeMismatch [ "An ASSERT directive is expected to be of type" ] expected given
prettyTypeMismatch ExpectBreachPartyContext expected given =
  standardTypeMismatch
    [ "The party named by BREACH BY is expected to be of the rule's party type."
    , "A LIST there names several parties, each of that type (or, when the party"
    , "type is itself a LIST, the one party). The party type here is"
    ] expected given
prettyTypeMismatch ExpectBreachReasonContext expected given =
  standardTypeMismatch [ "The BECAUSE clause of a BREACH is expected to be of type" ] expected given
prettyTypeMismatch ExpectRefuseMessageContext expected given =
  standardTypeMismatch [ "The message of a REFUSE is expected to be a string literal, of type" ] expected given
prettyTypeMismatch ExpectRecordCellContext expected given =
  standardTypeMismatch [ "The cell of a RECORD/COMMIT/ATTEST is expected to be of type" ] expected given
prettyTypeMismatch ExpectQuantifierCastContext expected given =
  standardTypeMismatch
    [ "The cast of an EVERY must be a constructor of the party type."
    , "This rule's party type is"
    ] expected given
prettyTypeMismatch ExpectQuantifierFilterContext expected given =
  standardTypeMismatch [ "The WHO clause of an EVERY is expected to be of type" ] expected given
prettyTypeMismatch ExpectQuantifierRollContext expected given =
  standardTypeMismatch
    [ "The IN clause of an EVERY is the list the group is drawn from, so it is"
    , "expected to be of type"
    ] expected given
prettyTypeMismatch ExpectJoinDeadlineContext expected given =
  standardTypeMismatch [ "The WITHIN on a join line (the deadline on the whole) is expected to be of type" ] expected given
  <> withinGotDate given
prettyTypeMismatch ExpectAnchoredDurationContext expected given =
  standardTypeMismatch
    [ "In WITHIN d OF anchor, everything before OF is the duration d, and inside"
    , "it OF is never a function call: WITHIN f OF x means f anchored at x. To"
    , "apply a function in the duration, bracket it (WITHIN (f OF x) OF ...) or"
    , "juxtapose its arguments (WITHIN f x OF ...). The duration is expected to"
    , "be of type"
    ] expected given
  <> withinGotDate given
prettyTypeMismatch ExpectBeforeInstantContext expected given =
  standardTypeMismatch
    [ "BEFORE closes the window at an instant, so it is expected to be of type" ]
    expected given
  <> if plainTypeEq given number
       then [ ""
            , "A NUMBER is a duration, and a duration is WITHIN's: write WITHIN d for a"
            , "deadline d after the clock starts, or WITHIN d OF <anchor> to count it"
            , "from somewhere else." ]
       else []
prettyTypeMismatch ExpectUpdateBaseContext expected given =
  standardTypeMismatch [ "The value before BUT WITH is expected to be of type" ] expected given

-- | The sentence a @WITHIN@ mismatch gains when what it was given is a DATE
-- (EVERY-EACH-QUANTIFIER-SPEC §5.1.2, R-X5: each edge word's mismatch names
-- the other word). Empty otherwise, so every older wording holds byte for
-- byte.
withinGotDate :: Type' Resolved -> [Text]
withinGotDate given
  | plainTypeEq given date =
      [ ""
      , "A DATE is an instant, and an instant is BEFORE's: write BEFORE <date> for"
      , "an absolute deadline, or WITHIN d OF <date> to count a duration from it."
      ]
  | otherwise = []

-- | Best effort, only small numbers will occur"
prettyOrdinal :: Int -> Text
prettyOrdinal 1 = "first"
prettyOrdinal 2 = "second"
prettyOrdinal 3 = "third"
prettyOrdinal n = Text.pack (show n) <> "th"


standardTypeMismatch :: [Text] -> Type' Resolved -> Type' Resolved -> [Text]
standardTypeMismatch prefix expected given =
  let (e, g) = prettyMismatchedTypes expected given
  in prefix ++
     [ ""
     , "  " <> e
     , ""
     , "but is here of type"
     , ""
     , "  " <> g
     ]

-- | Render the two sides of a type mismatch so that they can be told apart.
--
-- 'prettyLayout' prints a type from its surface names only — 'Unique's are
-- never part of any rendering — so two distinct types that happen to be spelled
-- the same (two @DECLARE Verdict@s in sibling sections, say) produced the
-- famously unhelpful
--
-- > must match ... namely
-- >   Verdict
-- > but is here of type
-- >   Verdict
--
-- When the two renderings collide we therefore append, to each side, where the
-- user-defined names it is built from were declared. Predefined names carry no
-- range and are skipped, so @LIST OF Verdict@ is annotated with @Verdict@ only;
-- if nothing can be said we fall back to the plain rendering rather than emit
-- an empty parenthesis. Placeholders from failed resolution are skipped too:
-- their 'getOriginal' is the *reference* site, so labelling it "defined at"
-- would lie.
prettyMismatchedTypes :: Type' Resolved -> Type' Resolved -> (Text, Text)
prettyMismatchedTypes expected given
  | e /= g    = (e, g)
  | otherwise = (annotate expected e, annotate given g)
  where
    e = prettyLayout expected
    g = prettyLayout given

    annotate :: Type' Resolved -> Text -> Text
    annotate t rendered =
      case mapMaybe describeHead (nubOrdOn getUnique (typeHeads t)) of
        []          -> rendered
        descriptions -> rendered <> " (" <> Text.intercalate ", " descriptions <> ")"

    describeHead :: Resolved -> Maybe Text
    describeHead r
      | isOutOfScope r = Nothing
      | otherwise      = do
          range <- rangeOf (getOriginal r)
          pure (prettyLayout r <> " defined at " <> prettySrcRange range)

prettyOptionallyNamedType :: OptionallyNamedType Resolved -> Text
prettyOptionallyNamedType (MkOptionallyNamedType _ Nothing  t) =
  "an unnamed input of type " <> prettyLayout t <> " (this is most likely an internal error)"
prettyOptionallyNamedType (MkOptionallyNamedType _ (Just r) t) =
  prettyLayout r <> " of type " <> prettyLayout t

-- | @r's f@, as the R5 collision diagnostics ask the author to write it.
openedProjection :: Name -> OpenedBinderDecl -> Text
openedProjection field b = prettyLayout b.binderName <> "'s " <> prettyLayout field

-- | A bare read of a field is checked as @r's f@ ('L4.Desugar.openFields'), and
-- @r@ is found by name and by type, like any name. If what it found is not
-- the input the field was opened from, the field read is the field of
-- something else (old smucclaw/l4-ide#982), and the read is reported once the
-- module is checked. Only a name found, and an input with a place in the
-- source to compare it by, are compared: a read the checker could not
-- resolve is reported already, and nothing is said where the places cannot
-- be told.
checkOpenedRead :: Name -> Expr Resolved -> Check ()
checkOpenedRead field re = do
  env <- ask
  for_ (rangeOf field >>= binderOfRead env) \ b -> case re of
    Var _ res@(Ref _ _ found)
      | Just want <- rangeOf b.binderName
      , captured env b want res found ->
          modifying' #openedCaptures (MkOpenedFieldCapture field b (rangeOf found) :)
    _ -> pure ()
  where
    -- Where a thing is declared tells it from the input, unless it has no place
    -- in the source: then the input is the one its GIVEN line declared, and
    -- anything else is a capture (a clause variable of a multi-clause rule, or
    -- a parameter that the desugarer made).
    captured env b want res found = case rangeOf found of
      Just got -> got `notElem` (want : b.alsoDeclaredAt)
      Nothing  -> Map.lookup want env.inputAt /= Just (getUnique res)
    -- the binder a rewritten read, or a name in a phrase that reads as a
    -- field, was opened from
    binderOfRead env r =
      Map.lookup r env.openedReads <|> (.openedFrom) <$> Map.lookup r env.openedPhraseItems

-- | @buyer IS A Buyer@ — the binder as its GIVEN line declared it.
openedBinderDecl :: OpenedBinderDecl -> Text
openedBinderDecl b =
  prettyLayout b.binderName <> " IS " <> Text.toUpper (typeArticle b.declaredType)
    <> " " <> prettyLayout b.declaredType

-- | @a@ or @an@, by the type's spelling, as the surface syntax spells it.
typeArticle :: Type' Name -> Text
typeArticle ty =
  case Text.uncons (Text.dropWhile (== '`') (prettyLayout ty)) of
    Just (ch, _) | Text.toLower (Text.singleton ch) `elem` ["a", "e", "i", "o", "u"] -> "an"
    _ -> "a"

-- | Where the binder was declared. Read off the GIVEN-line occurrence, which
-- carries a range even for the @GIVEN x IS A T@ + @DECIDE f IS ...@ form whose
-- 'Resolved' does not ('L4.Names.OpenedBinderDecl').
openedBinderAt :: OpenedBinderDecl -> Text
openedBinderAt b = prettySrcRangeM (rangeOf b.binderName)

siteWord :: OpeningSite -> Text
siteWord DeclarationOpening = "rule"
siteWord SectionOpening     = "section"

-- | @a@, @a and b@, @a, b and c@ — a list joined the way a sentence joins it.
oxford :: [Text] -> Text
oxford = \ case
  []  -> ""
  [x] -> x
  xs  -> Text.intercalate ", " (init xs) <> " and " <> last xs

-- | Show the name with its original / definition source range.
prettyResolvedWithRange :: Resolved -> Text
prettyResolvedWithRange r =
  case rangeOf (getOriginal r) of
    Nothing    -> prettyLayout r <> " (predefined)"
    Just range -> prettyLayout r <> " (defined at " <> prettySrcRange range <>  ")"

-- | Where something is defined, as the errors that name a definition say it:
-- @ (defined at file:line:col)@, or nothing when it has no place in the source.
definedAt :: Maybe SrcRange -> Text
definedAt = \ case
  Nothing    -> ""
  Just range -> " (defined at " <> prettySrcRange range <> ")"

-- | Show the name with its source range.
--
-- TODO: eventually, we will have to print a file path here for potentially external locations
prettyNameWithRange :: Name -> Text
prettyNameWithRange n =
  prettyLayout n <> " (at " <> prettySrcRangeM (rangeOf n) <> ")"

-- Note [Adding type information to all binders]
-- ~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
--
-- After typechecking, we add type information to the AST after
-- type checking.
--
-- Similarly to the NLG annotations, we need to be careful to add the
-- additional type information when the respective type information is
-- actually available.
-- For example, when new variables are brought into scope, consider:
--
-- @
--   ...
--   CONSIDER x
--   WHEN y FOLLOWED BY ys THEN y
--   OTHERWISE 0
-- @
--
-- then the 'Resolved' @y@ is only in scope within the 'checkBranch' code,
-- i.e. @THEN y@ part. Thus, we need to make sure to add type information
-- to @y@ after we have typechecked the body of branch.
--
-- The same logic is applied to anything that brings a new binder into
-- scope.
-- As a rule of thumb, whenever we use 'scope' within the typechecker,
-- some extra logic will need to be added.
--
-- Adding the type to the 'Resolved' will allow it to be collected into
-- the 'InfoTree' during 'toInfoTree'.


-- Note [passes]
-- ~~~~~~~~~~~~~
--
-- We need to perform the following passes / traversals:
--
-- 1. Scan for type-level definitions.
--
--    The goal of this pass is to bring names into scope for mutually recursive types. We need this
--    before we can scope- and kind-check type-level definitions.
--
--    Functions in this pass are called 'typeScan*'.
--
--    Kinds are currently *always* explicit. We can observe the kind of any type-level
--    declaration by looking at the declaration: For datatypes, this is obvious (the number of
--    explicit arguments is the kind). For type synonyms, this is less obvious, but we require
--    every type to be fully applied, so for type synonyms, all arguments also have to be
--    explicit.
--
--    Perhaps most interesting are type-level assumes. But once again, we can require that
--    type arguments are explicit, either in the type signature via a GIVEN, or in the appform.
--
--    So this means that we can build a kind environment of all known type-level entities by
--    performing one scan of the entire module. For sections, we build signatures mapping the
--    known names to their kinds and potentially containing sub-signatures.
--
-- 2. Scope and kind-check type-level definitions.
--
--    The goal of this pass is to fully resolve everything that lives on the type level. This is
--    a prerequisite for doing anything on the term-level.
--
--    Functions in this pass are called `kindInfer*` and `kindCheck*`.
--
-- 3. Scan for term-level definitions.
--
--    The goal of this pass is to bring names into scope for mutually recursive bindings. We need this
--    before we can scope- and type-check term-level definitions.
--
--    Functions in this pass are called `scan*`.
--
-- 4. Scope and type-check term-level definitions.
--
--    This also involves expanding type synonyms.
--    Functions in this pass are called `infer*`, `check*` and `match*`.
--
--    The typical types are:
--
--    inferX :: X Name -> Check (X Resolved, Type' Resolved)
--    checkX :: X Name -> Type' Resolved -> Check (X Resolved)


-- | What a rule of this modal is called in the message of 'ReadWordNotForModal'.
modalNoun :: DeonticModal -> Text
modalNoun = \ case
  DMust    -> "a duty (MUST)"
  DDo      -> "a duty (DO)"
  DMay     -> "a permission (MAY)"
  DMustNot -> "a prohibition (SHANT)"

modalKind :: DeonticModal -> Text
modalKind = \ case
  DMust    -> "duty"
  DDo      -> "duty"
  DMay     -> "permission"
  DMustNot -> "prohibition"

-- | The word to ask instead, where there is a natural one: the failure words of a
-- duty have their counterpart in a prohibition (it is violated, or kept) and in a
-- permission (it is exercised or lapses).
readWordHint :: ReadWord -> DeonticModal -> [Text]
readWordHint word modal = case (word, modal) of
  (w, DMustNot) | w `elem` [ReadEverFailed, ReadUncured, ReadRepaired, ReadPerformed] ->
    [ "", "A prohibition is not failed or performed: it is violated when it is done, and kept when its window ends with it not done. Ask VIOLATED or KEPT." ]
  (w, DMay) | w `elem` [ReadEverFailed, ReadUncured, ReadRepaired, ReadPerformed, ReadViolated, ReadKept] ->
    [ "", "A permission does not fail: it is exercised when it is used, and lapses when nobody uses it. Ask EXERCISED or LAPSED." ]
  (w, m) | w `elem` [ReadExercised, ReadLapsed, ReadViolated, ReadKept], m `elem` [DMust, DDo] ->
    [ "", "A duty is performed when it is done, and fails when its deadline passes with it not done. Ask PERFORMED or EVER FAILED." ]
  (w, DMustNot) | w `elem` [ReadExercised, ReadLapsed] ->
    [ "", "Ask VIOLATED or KEPT." ]
  (w, DMay) | w `elem` [ReadViolated, ReadKept] ->
    [ "", "Ask EXERCISED or LAPSED." ]
  _ -> []

-- | @a, b or c@.
orList :: [Text] -> Text
orList = \ case
  []  -> ""
  [x] -> x
  xs  -> Text.intercalate ", " (init xs) <> " or " <> last xs
