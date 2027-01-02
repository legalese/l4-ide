{-# LANGUAGE LambdaCase #-}

-- | The cases that a @CONSIDER@ has no answer for, as the checker found them, drawn
-- as a box of their own (legalese\/l4-ide#1641).
--
-- > DECIDE `is a home` k t IF CONSIDER k WHEN house THEN TRUE WHEN flat THEN t
--
-- says nothing of a boat, and evaluation stops there with an error. Read as an
-- OR of its rows ("L4.Viz.GuardedRows") the rule is FALSE for a boat, so a drawing
-- without the case gives a verdict where L4 gives none. With a 'MissingCases', the
-- @CONSIDER@ is drawn as the one a drafter writes who adds an @OTHERWISE@ that
-- refuses: a box behind every test that failed, @L4 has no answer for this case:
-- boat@, which both visualisers record as a leaf that evaluation can only refuse at.
--
-- The visualisers draw so only if their caller hands them the cases: the surfaces
-- that show a person the ladder or ask from it do (the language server, the web
-- editor, the service, the REPL). @l4 verify@, @l4 coverage@ and the exporters do
-- not: what they read is the rule as it is written.
--
-- What the checker does not report is not here: nothing is said of a @CONSIDER@
-- under @\@nonexhaustive@, or of one that the check gives up on. Nor of a rule written
-- as @DECIDE@ clauses, or of a row with the answer FALSE, which "L4.Viz.GuardedRows"
-- leaves out with its condition and whatever case that misses.
module L4.Viz.MissingCases
  ( MissingCases
  , noMissingCases
  , missingCasesFrom
  , guardedRows
  , labelled
  ) where

import Base
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Text as Text

import L4.Annotation (HasSrcRange (..), emptyAnno)
import L4.Parser.SrcSpan (SrcRange)
import L4.Syntax
import qualified L4.TypeCheck as TC
import L4.Viz.GuardedRows (GuardedRows, normaliseGuarded)
import qualified L4.Viz.VizExpr as V

------------------------------------------------------
-- What the checker found
------------------------------------------------------

-- | The cases the checker found missing from a module's @CONSIDER@s, by where each is:
-- each case as the checker's warning writes it, 'Nothing' for the rest of a type whose
-- values cannot be listed.
newtype MissingCases = MkMissingCases (Map.Map SrcRange [Maybe Text])
  deriving stock (Eq, Show, Generic)
  deriving anyclass (NFData)

-- | Nothing is known to be missing: every @CONSIDER@ is drawn as it is written.
noMissingCases :: MissingCases
noMissingCases = MkMissingCases Map.empty

-- | The cases that these findings of the checker say are missing. The checker may
-- say so more than once of one @CONSIDER@.
--
-- Not read: what it finds missing from a rule written as @DECIDE@ clauses
-- ('TC.PatternClausesMissing'). Such a rule is drawn from the tests its clauses are
-- compiled to, and the finding does not say at which of them a case is missing. To
-- guess it from the patterns put boxes into tests that were complete.
missingCasesFrom :: [TC.CheckErrorWithContext] -> MissingCases
missingCasesFrom findings = MkMissingCases $ Map.fromListWith (\new old -> List.nub (old <> new))
  [ (place, List.nub (map branch lhss))
  | found@(TC.MkCheckErrorWithContext (TC.CheckWarning (TC.PatternMatchesMissing lhss _)) _) <- findings
  , Just place <- [rangeOf found]
  ]
  where
    branch = \case
      When _ p -> patternName p
      Otherwise _ -> Nothing

-- | A missing case as the checker's warning writes it, if it has a name. A part that can
-- be anything (@JUST \`_\`@) says so: the box is read by people who do not write L4.
-- Decided by Claude 2027-01-02, pending Meng's review.
patternName :: Pattern Resolved -> Maybe Text
patternName = \case
  PatVar {} -> Nothing
  p | written == "OTHERWISE" -> Nothing
    | otherwise -> Just (Text.replace "`_`" "anything" written)
    where written = TC.prettyMissingPattern False p

------------------------------------------------------
-- The CONSIDER with the missing cases in it
------------------------------------------------------

-- | 'normaliseGuarded', of the expression with an @OTHERWISE@ put in for the cases
-- it misses. 'Nothing' where the expression is one box.
--
-- It can be one box because of the @OTHERWISE@: an arm that names a part
-- (@WHEN JUST x THEN FALSE@) has no test to draw, and can be left out only where
-- nothing says "and not that one". A box less is better than a wrong verdict.
guardedRows :: MissingCases -> Expr Resolved -> Maybe GuardedRows
guardedRows (MkMissingCases cases) e = normaliseGuarded $ case e of
  Consider ann scrutinee branches
    | isNothing (view annPmSynthetic ann)
    , Just missing <- (`Map.lookup` cases) =<< rangeOf ann ->
        Consider ann scrutinee (branches <> refusingOtherwise branches missing)
  _ -> e

-- | The @OTHERWISE@ for what is missing, unless nothing is, or a branch matches
-- anything.
refusingOtherwise :: [Branch Resolved] -> [Maybe Text] -> [Branch Resolved]
refusingOtherwise branches missing
  | null missing || any matchesAnything branches = []
  | otherwise =
      [MkBranch emptyAnno (Otherwise emptyAnno) (Refuse emptyAnno (Lit emptyAnno (StringLit emptyAnno (sentence missing))))]
  where
    matchesAnything = \case
      MkBranch _ (Otherwise _) _ -> True
      MkBranch _ (When _ PatVar {}) _ -> True
      _ -> False

------------------------------------------------------
-- What the box says
------------------------------------------------------

-- | The box's label, and the reason it refuses with. It says "L4 has no answer", and
-- not @REFUSE@, which would read as the drafter's own words.
sentence :: [Maybe Text] -> Text
sentence missing
  | null names = opening <> "any other case"
  | length names > mostNamed =
      opening <> "this case: " <> Text.intercalate ", " (take mostNamed names) <> " and others"
  | otherwise = opening <> "this case: " <> orList (names <> ["any other case" | Nothing `elem` missing])
  where
    names = catMaybes missing
    orList = \case
      [] -> ""
      [x] -> x
      xs -> Text.intercalate ", " (init xs) <> " or " <> last xs

opening :: Text
opening = "L4 has no answer for "

-- | The most cases a box names. The checker lists up to 128, and a box is one line.
-- Decided by Claude 2027-01-02, pending Meng's review.
mostNamed :: Int
mostNamed = 5

-- | The leaf drawn for a @REFUSE@: for the answer that 'guardedRows' put in, labelled
-- with its sentence, and for one the drafter wrote, as it was. The one put in is in no
-- source, so it has no place there.
labelled :: Expr Resolved -> V.IRExpr -> V.IRExpr
labelled e leaf = case (e, leaf) of
  (Refuse ann (Lit _ (StringLit _ said)), V.UBoolVar i nm value canInline atomId prior expansion phrase)
    | isNothing (rangeOf ann)
    , opening `Text.isPrefixOf` said ->
        V.UBoolVar i (V.MkName nm.unique said) value canInline atomId prior expansion phrase
  _ -> leaf
