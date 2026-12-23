-- | Put each script over whole numbers with whichever "L4.Prove.Restate" this is built against, ask z3, read the reply back
-- as an answer to the original, and, for a sat, ask z3 whether the original script holds at the values read back.
--   check Z3 SECONDS FILE...     one line per file and form: file, form, verdict, verdict at the model
module Main where

import Base
import qualified Data.Text as Text
import qualified Data.Text.IO as T
import System.Environment (getArgs)
import System.Process (readProcessWithExitCode)

import L4.Prove.Restate
import L4.Prove.Smt

main :: IO ()
main = do
  z3 : secs : files <- getArgs
  hSetBuffering stdout LineBuffering
  let ask s = do
        (_, out, _) <- readProcessWithExitCode z3 ["-smt2", "-in", "-T:" <> secs] (Text.unpack s)
        pure (Text.pack out)
      verdict t = case Text.lines t of
        l : _ | l `elem` ["sat", "unsat", "unknown", "timeout"] -> l
        l : _ -> "error: " <> Text.take 90 l
        [] -> "nothing"
  for_ files \f -> do
    src <- T.readFile f
    for_ [("whole" :: Text, restate), ("everyday", narrowed), ("wider", widened)] \(form, by) -> do
      (v, m) <- case by src of
        Left why -> pure ("as written: " <> Text.take 60 why, "-")
        -- (a sat to the wider question is no answer, so there is nothing to read)
        Right r | form == "wider" -> ask r.rsScript <&> \raw -> (verdict raw, "-")
        Right r -> ask r.rsScript >>= \raw -> case r.rsReply raw of
          Left why -> pure (verdict raw, "unread: " <> Text.take 90 (Text.unwords (Text.words why)))
          Right txt | verdict txt == "sat" -> (verdict txt,) <$> (ask (pinned src txt) <&> verdict)
                    | otherwise -> pure (verdict txt, "-")
      T.putStrLn (Text.intercalate "\t" [Text.pack f, form, v, m])
 where
  (<&>) = flip (<$>)

-- | The original script, with each value the reply gives asserted.
pinned :: Text -> Text -> Text
pinned src txt = case Text.breakOn "(check-sat)" src of
  (before, after) -> before <> Text.concat
    [ "(assert (= " <> renderSExpr n <> " " <> renderSExpr v <> "))\n"
    | Right (_ : SList ps : _) <- [parseSExprs txt], SList [n, v] <- ps ] <> after
