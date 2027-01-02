-- | What in a contract the duty tree ("LSP.L4.DutyTree") does not show, as the
-- file writes it. A tree with a part missing would say something else than the
-- contract does, so a contract that has any of this is not drawn at all.
--
-- Two kinds of thing are looked for. One is a form that the tree has no place
-- for: @EVERY@, @UNTIL@, @AFTER@ and their like. The other is an expression
-- that reads what a run has written down (@RECALL@, @EVER FAILED@, @THE
-- DEADLINE@): the tree works its conditions out beside the run, where the
-- ledger and the norm log are empty, and the answer would be wrong without a
-- word. So these are looked for wherever the contract can reach: in the rules
-- it calls and the helpers those call, in this file and in the ones it imports.
module LSP.L4.DutyTree.Unshown
  ( Reach
  , reachOf
  , unshownInRule
  , unshownInTrace
  , oneSpace
  ) where

import Base
import qualified Base.Map as Map
import qualified Base.Set as Set
import qualified Base.Text as Text
import Data.Char (isSpace)
import qualified Data.List as List
import Language.LSP.Protocol.Types (uriToFilePath)
import qualified Optics
import System.FilePath (takeFileName)

import L4.Annotation (AnnoElement_ (..), Anno_ (..), ConcreteSyntaxNode_ (..), CsnCluster_ (..), getAnno, rangeOf)
import L4.Lexer (displayPosToken)
import L4.Lts.WhatIf (Trace (..))
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))
import L4.Print (prettyLayout)
import L4.Syntax
import qualified L4.TypeCheck.Environment as TC

-- | What the names of a file, and of those it imports, stand for: for each name
-- that a declaration makes, the expressions written in that declaration (a
-- rule's body, a default, what a field MEANS).
data Reach = Reach
  { module'  :: Module Resolved
  , standsOn :: Map Unique [Expr Resolved]
  }

reachOf :: Module Resolved -> [Module Resolved] -> Reach
reachOf module' imported = Reach
  { module'
  , standsOn = Map.fromList (concatMap declarations (concat [ allSections s | MkModule _ _ s <- module' : imported ])) }
 where
  allSections s@(MkSection _ _ _ _ ds) = s : concat [ allSections s' | Section _ s' <- ds ]
  declarations (MkSection _ _ _ given ds) =
    [ (u, written g) | g <- toList given, u <- defined g ] <> concatMap declaration ds
  declaration d = case d of
    Declare {} -> made
    Decide {} -> made
    Assume {} -> made
    -- nothing is named by these; a section's own are read in their turn
    Directive {} -> []
    Import {} -> []
    Section {} -> []
    Timezone {} -> []
   where
    made = [ (u, written d) | u <- defined d ]
  defined :: Foldable t => t Resolved -> [Unique]
  defined t = [ getUnique r | r@Def {} <- toList t ]

written :: Optics.GPlate (Expr Resolved) a => a -> [Expr Resolved]
written = Optics.toListOf (Optics.gplate @(Expr Resolved))

-- | Every expression that these come to, those inside them included.
reached :: Reach -> [Expr Resolved] -> [Expr Resolved]
reached reach = go Set.empty
 where
  go _ [] = []
  go seen es =
    let new = nubOrd [ u | e <- es, r <- toList e, let u = getUnique r, not (Set.member u seen), Map.member u reach.standsOn ]
     in concatMap inside es <> go (foldr Set.insert seen new) (concat (mapMaybe (`Map.lookup` reach.standsOn) new))
  inside = Optics.toListOf (Optics.cosmosOf (Optics.gplate @(Expr Resolved)))

-- | A form as the file writes it, and where.
type Form = (Text, Maybe SrcRange)

-- | The sentence that stands in the place of a rule's tree, when its contract
-- has a form that the tree does not show; for a @#TRACE@, what it runs and its
-- events count too.
unshownInRule :: Reach -> Maybe (Decide Resolved) -> Maybe Trace -> Maybe Text
unshownInRule reach mrule mtrace =
  sentence "this contract" reach (concatMap formsOf (reached reach (foldMap written mrule <> foldMap exprsOf mtrace)))

-- | The same for what only a run comes to: a calendar period, which the clock of
-- the stages does not count. The rule by itself is drawn.
unshownInTrace :: Reach -> Trace -> Maybe Text
unshownInTrace reach t = sentence "this #TRACE" reach (concatMap periodForm (reached reach (exprsOf t)))
 where
  periodForm = \ case
    Regulative _ o | Just (MkDeadline _ d _) <- o.due, isPeriod d -> [("WITHIN " <> oneSpace (prettyLayout d), rangeOf d)]
    _ -> []
  isPeriod e = case Optics.view annInfo (getAnno e) of
    Just (TypeInfo (TyApp _ n []) _) -> getUnique n == TC.periodUnique
    _ -> False

exprsOf :: Trace -> [Expr Resolved]
exprsOf t = t.trContract : t.trStart : t.trEvents

-- | The forms of one expression, those of the expressions in it left out. Each
-- constructor is named, and every field of what an obligation is made of has a
-- place in a pattern, so that a form the language gets later does not pass
-- here unseen: it does not compile until somebody says whether the tree shows it.
formsOf :: Expr Resolved -> [Form]
formsOf = \ case
  -- what the tree shows
  RAnd {} -> []
  ROr {} -> []
  Regulative _ (MkDeonton _ subject (MkAction _ modal _act _provided) opens due until' join' _hence _lest) -> concat
    [ ofSubject subject, ofModal modal, foldMap ofOpening opens, foldMap ofDeadline due, foldMap ofEnding until', foldMap ofJoin join' ]
  Breach _ _by _because -> []
  IfThenElse {} -> []
  MultiWayIf {} -> []
  Consider {} -> []
  App {} -> []
  AppNamed {} -> []
  Where {} -> []
  LetIn {} -> []
  Refuse {} -> []
  -- what ends a part of a contract, and what is written down on the way
  Ended _ ends _part _next -> concatMap ofEnding ends
  e@(Record a _ _ _ official _) -> [(firstWord (if official then "COMMIT" else "RECORD") a, rangeOf e)]
  -- what reads a run
  e@(ReadNorm _ word _ _ _ _ _ _ _) -> [(readWordText word, rangeOf e)]
  e@ReadCell {} -> [("RECALL", rangeOf e)]
  e@(Lifecycle _ point) -> [(lifecyclePointWords point, rangeOf e)]
  -- what has one value wherever it is worked out
  And {} -> []
  Or {} -> []
  Implies {} -> []
  Equals {} -> []
  Not {} -> []
  Plus {} -> []
  Minus {} -> []
  Times {} -> []
  DividedBy {} -> []
  Modulo {} -> []
  Cons {} -> []
  Leq {} -> []
  Geq {} -> []
  Lt {} -> []
  Gt {} -> []
  Proj {} -> []
  Lam {} -> []
  Update {} -> []
  Phrase {} -> []
  Lit {} -> []
  Percent {} -> []
  List {} -> []
  Event {} -> []
  Fetch {} -> []
  Env {} -> []
  Post {} -> []
  Concat {} -> []
  AsString {} -> []
  Inert {} -> []
 where
  ofSubject = \ case
    Party _ _ -> []
    s@(Every _ _cast _member _roll _filter) -> [("EVERY", rangeOf s)]
  ofModal = \ case
    DMust -> []
    DMay -> []
    DMustNot -> []
    DDo -> []
  ofOpening o@(MkOpening a _ _) = [(firstWord "AFTER" a, rangeOf o)]
  ofDeadline = \ case
    MkDeadline _ _ Nothing -> []
    d@(MkDeadline _ _ (Just _)) -> [("WITHIN with OF", rangeOf d)]
    d@(MkBefore _ _) -> [("BEFORE", rangeOf d)]
  ofEnding = \ case
    l@(EndsUpon _ _ _) -> [("UNTIL", rangeOf l)]
    l@(EndsOnDay _ _ _ _ _) -> [("EXPIRES", rangeOf l)]
  ofJoin = \ case
    j@(JoinOnce _ (AllHave _) _) -> [("ONCE ALL HAVE", rangeOf j)]
    j@(JoinUpon _ _ _) -> [("UPON EACH", rangeOf j)]

-- | The word a node starts with, where two words make one node; else this one.
firstWord :: Text -> Anno -> Text
firstWord word a = fromMaybe word (listToMaybe
  [ w | AnnoCsn _ c <- a.payload, t <- c.payload.tokens, w <- Text.words (displayPosToken t) ])

-- | On one line, with one space for any white space, but for that in a text in
-- quotes: its spaces are a part of it, and @"a  b"@ is not @"a b"@.
oneSpace :: Text -> Text
oneSpace = Text.strip . outside
 where
  outside t = case Text.break (`elem` ['"', '`']) t of
    (before, rest)
      | Just (q, more) <- Text.uncons rest, Just (within, after) <- upTo q more ->
          spaces False before <> Text.cons q (Text.snoc (spaces (q == '"') within) q) <> outside after
      | otherwise -> spaces False before <> spaces False rest
  -- what stands before the quote that closes it, and after; a text can have a
  -- quote in it, after a backslash
  upTo :: Char -> Text -> Maybe (Text, Text)
  upTo q t = case Text.break (\ c -> c == q || (q == '"' && c == '\\')) t of
    (before, rest) -> Text.uncons rest >>= \ case
      (c, after) | c == q -> Just (before, after)
      _ -> (\ (more, after) -> (before <> Text.take 2 rest <> more, after)) <$> upTo q (Text.drop 2 rest)
  spaces inText = Text.concat . map (\ g -> if Text.all isSpace g && not (inText && Text.all (== ' ') g) then " " else g) . Text.groupBy (\ a b -> isSpace a == isSpace b)

-- | Each form once, where it is written first, the file's own before those of
-- the files it imports; the first three of them by name.
sentence :: Text -> Reach -> [Form] -> Maybe Text
sentence what reach forms = case nubOrdOn fst (List.sortOn (place . snd) forms) of
  [] -> Nothing
  found -> Just ("The duty tree does not show " <> what <> " yet: it uses " <> listed (splitAt 3 (map said found)) <> ".")
 where
  listed = \ case
    (named, more@(_ : _)) -> Text.intercalate ", " named <> " and " <> Text.pack (show (length more)) <> " more"
    (named, []) -> case List.unsnoc named of
      Just (most@(_ : _), final) -> Text.intercalate ", " most <> " and " <> final
      _ -> Text.concat named
  said (word, at) = word <> maybe "" (\ r -> " (line " <> Text.pack (show r.start.line) <> fileOf r <> ")") at
  fileOf r
    | r.moduleUri == here = ""
    | otherwise = " of " <> maybe (getUri uri) (Text.pack . takeFileName) (uriToFilePath uri)
   where
    uri = fromNormalizedUri r.moduleUri
  place = \ case
    Just r -> (if r.moduleUri == here then 0 else 1 :: Int, Just (r.moduleUri, r.start))
    Nothing -> (2, Nothing)
  MkModule _ here _ = reach.module'
