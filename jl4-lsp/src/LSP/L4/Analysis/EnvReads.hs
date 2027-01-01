-- | Which environment variables an expression can read with @ENV@, read off the
-- source and not off a run of it: nothing here is evaluated.
--
-- An answer about a file that uses @ENV@ may be the answer of the machine it
-- was worked out on, and a report of one says so. The walk takes in every
-- definition the expression names, whether or not a run would come to it, so
-- what is said is that the answer /may/ come from the environment.
module LSP.L4.Analysis.EnvReads
  ( envReads
  , envSentence
  ) where

import Base
import qualified Base.Text as Text
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified Optics

import L4.Syntax
import qualified L4.TypeCheck as TC

-- | The variables that an expression can read with @ENV@: the ones written in
-- it, and in every definition it names, in the modules given (the file and its
-- imports). 'Nothing' stands for one whose name is not written as a text: the
-- file works it out, or hands @ENV@ on as a function.
envReads :: [Module Resolved] -> Expr Resolved -> [Maybe Text]
envReads modules asked = nubOrd (walk Set.empty [asked])
 where
  defined = Map.fromList
    [ (getUnique name, body)
    | m <- modules
    , MkDecide _ _ (MkAppForm _ name _ _) body <- Optics.toListOf (Optics.gplate @(Decide Resolved)) m ]

  walk _ [] = []
  walk seen (e : es) = concatMap readHere parts <> walk seen' (named <> es)
   where
    parts = Optics.toListOf (Optics.cosmosOf (Optics.gplate @(Expr Resolved))) e
    new = Set.fromList (map getUnique (Optics.toListOf (Optics.gplate @Resolved) e)) `Set.difference` seen
    seen' = Set.union seen new
    named = mapMaybe (`Map.lookup` defined) (Set.toList new)

  readHere = \case
    Env _ name -> [written name]
    App _ f args
      | getUnique f == TC.envUnique -> [case args of [name] -> written name; _ -> Nothing]
    _ -> []

  written = \case
    Lit _ (StringLit _ name) -> Just name
    _ -> Nothing

-- | The one sentence said of an answer about something that uses @ENV@:
-- @what@ is what uses it, and the names are 'envReads'.
envSentence :: Text -> [Maybe Text] -> Text
envSentence what names =
  "This answer may come from this machine's environment: " <> what <> " uses ENV, which reads " <> listed <> " there"
 where
  quoted = [ "\"" <> n <> "\"" | Just n <- names ]
  listed = case quoted of
    [] -> "a variable whose name the file works out"
    _ ->
      (if length quoted == 1 then "the variable " else "the variables ")
        <> Text.intercalate ", " quoted
        <> (if any isNothing names then " and one whose name the file works out" else "")
