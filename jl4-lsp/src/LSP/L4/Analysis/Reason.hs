-- | Why an analysis could not say more, in the words of a rule's author: what
-- stood in the way, where it is written, and the smallest change that gets
-- further. Every reason is given, not only the first.
module LSP.L4.Analysis.Reason
  ( Reason (..)
  , gapReasons
  , deeper
  , reasonLines
  , reasonText
  , reasonJson
  , ignoredNote
  , countedAs
  , countedElse
  ) where

import Base
import qualified Base.Text as Text
import qualified Data.Aeson as Aeson

import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))
import qualified Data.Set as Set
import L4.Prove.Lower (Counted (..), Gap (..), Obligation (..))

import LSP.L4.Analysis.Report

data Reason = Reason
  { what   :: Text
  , at     :: Maybe SrcRange
  , advice :: Text
    -- ^ what to change to get further; empty where nothing would help
  }
  deriving stock (Eq)

-- | How the rules count a day that a month does not have, and what would be if
-- they counted it the other way.
countedAs, countedElse :: Set.Set Counted -> Text
countedAs ways = "a day that a month does not have, such as 31 February, " <> case Set.toList ways of
  [LastOfMonth] -> "counts as the last day of the month"
  [IntoNextMonth] -> "runs on into the next month"
  _ -> "counts as the rules say"
countedElse ways = "if it counted " <> case Set.toList ways of
  [LastOfMonth] -> "as the first day of the next month"
  [IntoNextMonth] -> "as the last day of the month"
  _ -> "the other way"

-- | What a question depends on that the solver is told nothing about, given the
-- depth that was asked for.
gapReasons :: Surface -> Int -> Obligation -> [Reason]
gapReasons surface asked ob = nubOrdOn (\r -> (r.what, r.at)) (map reason ob.obGaps)
 where
  reason g
    | g.gapDeep = Reason
        { what = g.gapWhat <> " calls itself more than " <> Text.pack (show ob.obDepth) <> " times"
        , at = g.gapAt
        , advice = deeper surface asked ob }
    | Text.null g.gapRule = Reason
        { what = g.gapWhat <> " are too large to write out in full"
        , at = Nothing
        , advice = "ask about fewer of them at once: what a rule gives can be passed in as an input (a GIVEN or an ASSUME)" }
    | otherwise = Reason
        { what = "no solver can work out " <> g.gapWhat <> " in `" <> g.gapRule <> "`"
        , at = g.gapAt
        , advice = "pass its value in as an input (a GIVEN or an ASSUME), and it is only one more value to try" }

-- | How to have a rule that calls itself written out further, if it can be.
deeper :: Surface -> Int -> Obligation -> Text
deeper surface asked ob
  | ob.obDepth < asked = "deeper, the question is too large for a solver"
  | otherwise = "raise " <> surface.option "depth" <> " for more"

-- | One line for each reason, with every place it is met, and what to do about it once for all those it
-- is the answer to.
reasonLines :: Style -> [Reason] -> [Text]
reasonLines style rs =
  concat
    [ [ "- " <> w <> (if null places then "" else dim style ("  " <> Text.intercalate ", " places))
      | w <- nubOrd (map (.what) group'), let places = [ showRange r.at | r <- group', r.what == w, isJust r.at ] ]
        <> [ dim style ("  " <> a) | not (Text.null a) ]
    | a <- nubOrd (map (.advice) rs), let group' = filter ((== a) . (.advice)) rs ]

-- | All of them in one sentence.
reasonText :: [Reason] -> Text
reasonText rs = Text.intercalate "; " [ r.what <> maybe "" (const (" (" <> showRange r.at <> ")")) r.at | r <- rs ]

reasonJson :: Reason -> Aeson.Value
reasonJson r = Aeson.object
  [ "what" Aeson..= r.what
  , "line" Aeson..= fmap (\rg -> rg.start.line) r.at
  , "advice" Aeson..= r.advice ]

-- | The fields an analysis passed over, with their types.
ignoredNote :: [(Text, Text)] -> Maybe Text
ignoredNote = \case
  [] -> Nothing
  fs -> Just ("ignored, as no rule asked about reads " <> (if length fs == 1 then "it" else "them") <> ": "
              <> Text.intercalate ", " [ "`" <> f <> "` (" <> t <> ")" | (f, t) <- nubOrd fs ])
